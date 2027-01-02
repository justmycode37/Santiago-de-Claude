use crate::*;
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::*;
use rustc_hash::FxHashMap;
use std::sync::atomic::Ordering;
use std::sync::Arc;

mod egress;
mod overtaking;

const D0: Date = 20_000;
const EARLY_SLACK: Secs = 300;
const N_DAYS: u32 = 16;
const QD: Date = D0 + 3;
const INF: Secs = Secs::MAX;
const fn hm(h: i32, m: i32) -> Secs {
    h * 3600 + m * 60
}
fn n_stops(tt: &Timetable, t: TripIdx) -> usize {
    tt.pattern_stops(tt.trips[t as usize].pattern).len()
}
fn sorted<T: Ord>(mut v: Vec<T>) -> Vec<T> {
    v.sort();
    v
}

struct PTrip {
    id: usize,
    service: ServiceIdx,
    times: Vec<Secs>,
}
struct PPat(LineIdx, Vec<StopIdx>, Vec<u8>, Vec<PTrip>);
#[derive(Default)]
struct Builder {
    tt: Timetable,
    pats: Vec<PPat>,
    n_trips: usize,
    conts: Vec<(usize, usize, ServiceIdx)>,
}
struct Built {
    tt: Timetable,
    trips: Vec<TripIdx>,
}

impl Builder {
    fn new() -> Self {
        let mut b = Builder::default();
        (b.tt.start_date, b.tt.n_days, b.tt.service_words) = (D0, N_DAYS, 1);
        b.tt.strings.push(String::new());
        b.tt.agencies.push(Agency { gtfs_id: "a".into(), name: "A".into() });
        b.tt.service_bits.push((1u64 << N_DAYS) - 1);
        b
    }
    fn service(&mut self, days: &[u32]) -> ServiceIdx {
        self.tt.service_bits.push(days.iter().fold(0, |m, d| m | (1u64 << d)));
        self.tt.service_bits.len() as ServiceIdx - 1
    }
    fn stop_at(&mut self, name: &str, x: f32, y: f32) -> StopIdx {
        let (s, pos) = (self.tt.stops.len() as StopIdx, LatLon::from_xy(x, y));
        self.tt.stations.push(Station {
            gtfs_id: name.into(),
            name: name.into(),
            pos,
            didok: 0,
            stops: vec![s],
            weight: 1,
            modes: 0,
        });
        self.tt.stops.push(Stop {
            gtfs_id: name.into(),
            sloid: String::new(),
            station: s,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: Precision::Edge,
            compass: -1,
            access: QuayAccess::Unknown,
            modes: 0,
        });
        s
    }
    fn stop(&mut self, name: &str) -> StopIdx {
        self.stop_at(name, self.tt.stops.len() as f32 * 10_000.0, 0.0)
    }
    fn stops<const N: usize>(&mut self, names: [&str; N]) -> [StopIdx; N] {
        names.map(|n| self.stop(n))
    }
    fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
        self.tt.lines.push(Line {
            gtfs_route_id: name.into(),
            name: name.into(),
            category: String::new(),
            mode,
            route_type: 0,
            agency: 0,
        });
        self.tt.lines.len() as LineIdx - 1
    }
    fn pat(&mut self, line: LineIdx, stops: &[StopIdx], flags: &[u8]) -> usize {
        assert_eq!(stops.len(), flags.len());
        self.pats.push(PPat(line, stops.to_vec(), flags.to_vec(), Vec::new()));
        self.pats.len() - 1
    }
    fn pattern(&mut self, line: LineIdx, stops: &[StopIdx]) -> usize {
        self.pat(line, stops, &vec![0; stops.len()])
    }
    fn trip_on(&mut self, pat: usize, service: ServiceIdx, times: &[(Secs, Secs)]) -> usize {
        assert_eq!(times.len(), self.pats[pat].1.len());
        let id = self.n_trips;
        self.n_trips += 1;
        self.pats[pat].3.push(PTrip { id, service, times: times.iter().flat_map(|&(a, d)| [a, d]).collect() });
        id
    }
    fn trip_flat(&mut self, pat: usize, service: ServiceIdx, times: &[Secs]) -> usize {
        self.trip_on(pat, service, &times.iter().map(|&t| (t, t)).collect::<Vec<_>>())
    }
    fn trip(&mut self, pat: usize, times: &[Secs]) -> usize {
        self.trip_flat(pat, 0, times)
    }
    fn trip_at(&mut self, line: LineIdx, stops: &[StopIdx], times: &[Secs]) -> usize {
        let p = self.pattern(line, stops);
        self.trip(p, times)
    }
    fn every(&mut self, pat: usize, first: Secs, hw: Secs, count: usize, offs: &[Secs]) -> Vec<usize> {
        (0..count)
            .map(|i| self.trip(pat, &offs.iter().map(|o| first + i as Secs * hw + o).collect::<Vec<_>>()))
            .collect()
    }
    fn cont(&mut self, from: usize, to: usize, service: ServiceIdx) {
        self.conts.push((from, to, service));
    }
    fn build(mut self) -> Built {
        let (mut map, mut by_stop) = (vec![0; self.n_trips], vec![Vec::new(); self.tt.stops.len()]);
        for (p, PPat(line, stops, flags, mut trips)) in std::mem::take(&mut self.pats).into_iter().enumerate() {
            trips.sort_by_key(|t| t.times[1]);
            let tt = &mut self.tt;
            tt.patterns.push(Pattern {
                line,
                stops_off: tt.pattern_stops.len() as u32,
                n_stops: stops.len() as u16,
                trips_off: tt.trips.len() as u32,
                n_trips: trips.len() as u32,
            });
            for (i, &s) in stops.iter().enumerate() {
                by_stop[s as usize].push((p as PatternIdx, i as u16));
                tt.stops[s as usize].modes |= tt.lines[line as usize].mode.bit();
            }
            tt.pattern_stops.extend(&stops);
            tt.pattern_flags.extend(&flags);
            for t in trips {
                map[t.id] = tt.trips.len() as TripIdx;
                tt.strings.push(format!("trip{}", t.id));
                tt.strings.push(format!("ch:1:sjyid:{}", t.id / 2));
                let n = tt.strings.len() as u32;
                tt.trips.push(Trip {
                    pattern: p as PatternIdx,
                    service: t.service,
                    headsign: 0,
                    short_name: 0,
                    gtfs_id: n - 2,
                    sjyid: n - 1,
                    flags: 0,
                    headway_s: 0,
                    pad: 0,
                });
                tt.times.extend(&t.times);
            }
        }
        let tt = &mut self.tt;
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
        Built { tt: self.tt, trips: map }
    }
}

/// Compact network builder: stops `0..n`, trips grouped into patterns by `(mode, stops)`.
fn net(n: usize, trips: &[(Mode, &[StopIdx], &[Secs])]) -> World {
    let mut b = Builder::new();
    for i in 0..n {
        b.stop(&format!("S{i}"));
    }
    let mut lines: FxHashMap<Mode, LineIdx> = FxHashMap::default();
    let mut pats: FxHashMap<(LineIdx, Vec<StopIdx>), usize> = FxHashMap::default();
    for &(mode, stops, times) in trips {
        let l = *lines.entry(mode).or_insert_with(|| b.line(mode.as_str(), mode));
        let p = *pats.entry((l, stops.to_vec())).or_insert_with(|| b.pattern(l, stops));
        b.trip(p, times);
    }
    World::new(b)
}

fn footpaths(n_stops: usize, list: &[(StopIdx, StopIdx, u16, u16)]) -> Footpaths {
    let mut fp = Footpaths { off: vec![0; n_stops + 1].into(), ..Default::default() };
    for &(from, to, var_m, fix_s) in &sorted(list.to_vec()) {
        fp.off[from as usize + 1] += 1;
        fp.edges.push(FootpathEdge { to, var_m, fix_s });
    }
    for i in 0..n_stops {
        fp.off[i + 1] += fp.off[i];
    }
    fp
}

#[derive(Default)]
struct TestLive {
    map: FxHashMap<(Date, TripIdx), TripLive>,
    bounds: Option<DelayIndex>,
}
impl TestLive {
    fn delay(&mut self, date: Date, trip: TripIdx, n: usize, from_pos: usize, secs: i32) -> &mut Self {
        let l = self.map.entry((date, trip)).or_insert_with(|| TripLive::with_stops(n));
        l.resize_stops(n);
        for i in 0..n {
            let d = if i >= from_pos { secs } else { 0 };
            l.set_arr_delay(i, d);
            l.set_dep_delay(i, d);
        }
        l.observed_pos = -1;
        self
    }
    fn cancel(&mut self, date: Date, trip: TripIdx) -> &mut Self {
        self.map.entry((date, trip)).or_default().cancelled = true;
        self
    }
    fn skip(&mut self, date: Date, trip: TripIdx, n: usize, pos: usize) -> &mut Self {
        self.map.entry((date, trip)).or_insert_with(|| TripLive::with_stops(n)).set_skipped(pos, true);
        self
    }
    fn index(&mut self, tt: &Timetable) -> &mut Self {
        self.bounds = Some(DelayIndex::build(Some(tt), self.map.iter().map(|(&(d, t), l)| (d, t, l))));
        self
    }
    fn delayed(date: Date, trip: TripIdx, n: usize, from_pos: usize, secs: i32) -> Self {
        let mut l = Self::default();
        l.delay(date, trip, n, from_pos, secs);
        l
    }
    fn cancelled(date: Date, trip: TripIdx) -> Self {
        let mut l = Self::default();
        l.cancel(date, trip);
        l
    }
    fn skipped(date: Date, trip: TripIdx, n: usize, pos: usize) -> Self {
        let mut l = Self::default();
        l.skip(date, trip, n, pos);
        l
    }
    fn one(date: Date, trip: TripIdx, tl: TripLive) -> Self {
        let mut l = Self::default();
        l.map.insert((date, trip), tl);
        l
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
        self.bounds.as_ref().map_or(DelayBounds { max: self.max_delay(), pattern: &[], stop: &[] }, |b| b.get(date))
    }
}

struct GlobalOnly<'a>(&'a TestLive);
impl LiveView for GlobalOnly<'_> {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.0.trip(date, trip)
    }
    fn max_delay(&self) -> Secs {
        self.0.max_delay()
    }
}

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
    fn range(&mut self, lo: i32, hi: i32) -> i32 {
        lo + self.below((hi - lo + 1) as u64) as i32
    }
}

struct World {
    rt: Router,
    trips: Vec<TripIdx>,
    none: Footpaths,
    single: Vec<(StopIdx, Secs)>,
}
impl World {
    fn new(b: Builder) -> Self {
        let built = b.build();
        let n = built.tt.stops.len();
        World {
            rt: Router::new(Arc::new(built.tt)),
            trips: built.trips,
            none: footpaths(n, &[]),
            single: (0..n as StopIdx).map(|s| (s, 0)).collect(),
        }
    }
    fn tt(&self) -> &Timetable {
        self.rt.timetable()
    }
    fn t(&self, id: usize) -> TripIdx {
        self.trips[id]
    }
    fn plan(&self, q: &Query) -> Vec<Journey> {
        let js = self.rt.plan(q);
        for j in &js {
            if let Err(e) = check_journey(self.tt(), q, j) {
                panic!("invalid journey: {e}\nvia {:?}\n{j:#?}", q.via);
            }
        }
        assert!(js.windows(2).all(|w| w[0].dep <= w[1].dep), "not sorted by departure");
        js
    }
    fn pq<'a>(&'a self, from: Secs, acc: &'a [(StopIdx, Secs)], egr: &'a [(StopIdx, Secs)]) -> Q<'a> {
        Q(self, Query::new(QD, from, acc, egr, &self.none))
    }
    fn q(&self, from: Secs, a: StopIdx, z: StopIdx) -> Q<'_> {
        self.pq(from, &self.single[a as usize..=a as usize], &self.single[z as usize..=z as usize])
    }
    fn go(&self, from: Secs, a: StopIdx, z: StopIdx) -> Vec<Journey> {
        self.q(from, a, z).run()
    }
    fn go_live(&self, from: Secs, a: StopIdx, z: StopIdx, live: &dyn LiveView) -> Vec<Journey> {
        self.q(from, a, z).live(live).run()
    }
}

struct Q<'a>(&'a World, Query<'a>);
impl<'a> Q<'a> {
    fn date(mut self, d: Date) -> Self {
        self.1.date = d;
        self
    }
    fn win(mut self, w: Secs) -> Self {
        self.1.window = w;
        self
    }
    fn max_arr(mut self, m: Option<Secs>) -> Self {
        self.1.max_arr = m;
        self
    }
    fn max_tr(mut self, k: u8) -> Self {
        self.1.max_transfers = k;
        self
    }
    fn margin(mut self, m: Secs) -> Self {
        self.1.transfer_margin = m;
        self
    }
    fn modes(mut self, m: u16) -> Self {
        self.1.modes = m;
        self
    }
    fn live(mut self, l: &'a dyn LiveView) -> Self {
        self.1.live = Some(l);
        self
    }
    fn ob(mut self, o: Option<Onboard>) -> Self {
        self.1.onboard = o;
        self
    }
    fn late(mut self, l: &'a [Secs]) -> Self {
        self.1.access_late = l;
        self
    }
    fn fp(mut self, f: &'a Footpaths) -> Self {
        self.1.footpaths = f;
        self
    }
    fn via(mut self, v: &'a [Via<'a>]) -> Self {
        self.1.via = v;
        self
    }
    fn walk(mut self, speed: f32, max: Secs) -> Self {
        (self.1.walk_speed, self.1.max_walk) = (speed, max);
        self
    }
    fn run(self) -> Vec<Journey> {
        self.0.plan(&self.1)
    }
}

type Ride = (TripIdx, u16, u16);
fn rides(j: &Journey) -> Vec<Ride> {
    j.legs
        .iter()
        .filter_map(|l| match *l {
            Leg::Ride { trip, from_pos, to_pos, .. } => Some((trip, from_pos, to_pos)),
            _ => None,
        })
        .collect()
}
fn rides0(js: &[Journey]) -> Vec<Ride> {
    rides(&js[0])
}
fn arrs(js: &[Journey]) -> Vec<Secs> {
    js.iter().map(|j| j.arr).collect()
}
fn deps(js: &[Journey]) -> Vec<Secs> {
    js.iter().map(|j| j.dep).collect()
}
fn rda(js: &[Journey]) -> Vec<(Vec<Ride>, Secs, Secs)> {
    js.iter().map(|j| (rides(j), j.dep, j.arr)).collect()
}
fn dat(js: &[Journey]) -> Vec<(Secs, Secs, u8)> {
    js.iter().map(|j| (j.dep, j.arr, j.transfers)).collect()
}
fn plan_key(q: &Query, js: &[Journey]) -> Vec<(Secs, Secs, u8)> {
    let plain = q.window == 0 && q.onboard.is_none();
    js.iter().map(|j| (if plain { 0 } else { j.dep }, j.arr, j.transfers)).collect()
}
/// Seconds from the start of the query's day to the start of `date` (a time zone lookup: slow, so not asked for at every stop).
fn day_shift(q: &Query, date: Date) -> Secs {
    (time::service_day_start_unix(date) - time::service_day_start_unix(q.date)) as Secs
}
fn live_times(tt: &Timetable, q: &Query, trip: TripIdx, date: Date, shift: Secs, pos: usize) -> (Secs, Secs, bool) {
    let l = q.live.and_then(|l| l.trip(date, trip));
    (
        tt.arr(trip, pos) + shift + l.map_or(0, |l| l.arr_delay_at(pos)),
        tt.dep(trip, pos) + shift + l.map_or(0, |l| l.dep_delay_at(pos)),
        l.is_some_and(|l| l.is_skipped(pos)),
    )
}

fn check_journey(tt: &Timetable, q: &Query, j: &Journey) -> Result<(), String> {
    let ok = |c: bool, msg: &str| if c { Ok(()) } else { Err(msg.to_string()) };
    ok(j.legs.len() >= 2, "too few legs")?;
    let (mut at, mut ready, mut last_arr, mut prev_ride, mut prev_was_ride, mut n_rides) =
        (None, Secs::MIN, Secs::MIN, None, false, 0usize);
    let (mut vi, mut stay_until) = (0usize, Secs::MIN);
    let mut at_place: Option<(usize, Secs, bool, bool)> = None;
    let walk_of = |l: &[(StopIdx, Secs)], s: StopIdx| l.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    let advance_vias = |vi: &mut usize, stay_until: &mut Secs, to: StopIdx, mut until: Secs, next_dep: Secs| {
        while let Some(v) = q.via.get(*vi).filter(|v| v.stops.contains(&to) && next_dep >= until + v.stay) {
            *vi += 1;
            until += v.stay;
            *stay_until = until;
        }
    };
    let n = j.legs.len();
    for (li, &leg) in j.legs.iter().enumerate() {
        match leg {
            Leg::Access { to, dep, arr } => {
                ok(li == 0 && q.onboard.is_none(), "access")?;
                let a = q.access.iter().filter(|a| a.0 == to).map(|a| a.1).min().ok_or("access stop")?;
                let late = q
                    .access
                    .iter()
                    .position(|&(s, _)| s == to)
                    .and_then(|i| q.access_late.get(i))
                    .copied()
                    .unwrap_or(0);
                ok(
                    arr - dep == a + late
                        && dep == j.dep
                        && dep + late >= q.from
                        && (q.window == 0 || dep + late <= q.from + q.window),
                    "access times",
                )?;
                (at, ready, prev_was_ride) = (Some(to), arr, false);
                let first_dep = j
                    .legs
                    .iter()
                    .find_map(|l| if let Leg::Ride { dep, .. } = *l { Some(dep) } else { None })
                    .unwrap_or(Secs::MIN);
                advance_vias(&mut vi, &mut stay_until, to, arr, first_dep);
            }
            Leg::Ride { trip, date, from_pos, to_pos, dep, arr, stay_seated, onboard } => {
                let p = tt.trips[trip as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                ok(
                    tt.trip_active(trip, date)
                        && (q.modes & tt.trip_line(trip).mode.bit() != 0 || onboard)
                        && from_pos <= to_pos
                        && (to_pos as usize) < stops.len(),
                    "ride meta",
                )?;
                let shift = day_shift(q, date);
                let ((_, ldep, skip_from), (larr, _, skip_to)) = (
                    live_times(tt, q, trip, date, shift, from_pos as usize),
                    live_times(tt, q, trip, date, shift, to_pos as usize),
                );
                if onboard {
                    let ob = q.onboard.ok_or("onboard")?;
                    ok(
                        li == 0
                            && ob.trip == trip
                            && ob.date == date
                            && ob.next_pos == from_pos
                            && dep == q.from
                            && j.dep == q.from
                            && arr == larr.max(q.from),
                        "onboard",
                    )?;
                } else if stay_seated {
                    let (pt, pd, ppos) = prev_ride.filter(|_| prev_was_ride).ok_or("stay_seated")?;
                    ok(
                        ppos as usize == n_stops(tt, pt) - 1
                            && from_pos == 0
                            && dep == ldep
                            && arr == larr
                            && to_pos > from_pos,
                        "cont",
                    )?;
                    ok(
                        tt.continuations_from(pt)
                            .iter()
                            .any(|c| c.to == trip && (c.service == NONE || tt.service_active(c.service, pd))),
                        "no cont",
                    )?;
                } else {
                    ok(
                        !prev_was_ride
                            && Some(stops[from_pos as usize]) == at
                            && flags[from_pos as usize] & FLAG_NO_PICKUP == 0
                            && !skip_from
                            && dep == ldep
                            && arr == larr
                            && dep >= ready
                            && dep >= stay_until
                            && to_pos > from_pos,
                        "ride",
                    )?;
                }
                let gets_off = !matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: true, .. }));
                ok(
                    (!gets_off || flags[to_pos as usize] & FLAG_NO_DROPOFF == 0) && (!skip_to || onboard) && arr >= dep,
                    "alight",
                )?;
                n_rides += !stay_seated as usize;
                let live = q.live.and_then(|l| l.trip(date, trip));
                let to_place =
                    |v_i: usize| matches!(j.legs.get(li + 1), Some(Leg::ToVia { via, .. }) if *via as usize == v_i);
                for (i, &st) in stops
                    .iter()
                    .enumerate()
                    .take(to_pos as usize + 1)
                    .skip(from_pos as usize + !(onboard || stay_seated) as usize)
                {
                    if live.is_some_and(|l| l.is_stop_skipped(i)) {
                        continue;
                    }
                    while q.via.get(vi).is_some_and(|v| v.stay == 0 && v.stops.contains(&st))
                        && !(i == to_pos as usize && to_place(vi))
                    {
                        vi += 1;
                    }
                }
                let on = j.legs[li + 1..].iter().find_map(|l| match *l {
                    Leg::Ride { dep, stay_seated: false, .. } | Leg::Egress { dep, .. } | Leg::ToVia { dep, .. } => {
                        Some(dep)
                    }
                    _ => None,
                });
                let mut until = arr;
                while let Some(v) = q.via.get(vi).filter(|v| {
                    gets_off
                        && !to_place(vi)
                        && v.stops.contains(&stops[to_pos as usize])
                        && on.is_some_and(|d| d >= until + v.stay)
                }) {
                    vi += 1;
                    until += v.stay;
                    stay_until = until;
                }
                (at, last_arr, prev_ride, prev_was_ride) =
                    (Some(stops[to_pos as usize]), arr, Some((trip, date, to_pos)), true);
            }
            Leg::Transfer { from, to, dep, arr, var_m, fix_s, stay } => {
                let stays: Secs = q.via.iter().map(|v| v.stay).sum();
                ok(
                    prev_was_ride && Some(from) == at && dep >= last_arr && dep - last_arr <= stay && stay <= stays,
                    "transfer",
                )?;
                if from == to {
                    ok(var_m == 0 && fix_s == 0 && arr == dep, "same-stop")?;
                } else {
                    ok(q.footpaths.get(from, to) == Some((var_m, fix_s)), "footpath")?;
                    let w = walk_secs(var_m as f32, fix_s as f32, q.walk_speed).ceil() as Secs;
                    ok(arr - dep == w && w <= q.max_walk, "walk")?;
                }
                (at, ready, prev_was_ride) = (Some(to), arr + q.transfer_margin + stay - (dep - last_arr), false);
                let next_dep = if let Some(Leg::Ride { dep, .. }) = j.legs.get(li + 1) { *dep } else { Secs::MIN };
                advance_vias(&mut vi, &mut stay_until, to, arr, next_dep);
                ok(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "transfer->ride")?;
            }
            Leg::ToVia { via, from, dep, arr } => {
                let v = q
                    .via
                    .get(via as usize)
                    .filter(|_| via as usize <= vi && (via as usize) < MAX_VIA)
                    .ok_or("to_via order")?;
                let own = from != NONE && v.stops.contains(&from);
                if from == NONE {
                    ok(
                        li == 0
                            && via == 0
                            && q.onboard.is_none()
                            && dep == j.dep
                            && dep >= q.from
                            && (q.window == 0 || dep <= q.from + q.window)
                            && v.from_origin == Some(arr - dep),
                        "to_via origin",
                    )?;
                } else {
                    ok(
                        prev_was_ride
                            && Some(from) == at
                            && dep == last_arr.max(stay_until)
                            && walk_of(v.arrive, from) == Some(arr - dep),
                        "to_via stop",
                    )?;
                }
                (at_place, prev_was_ride) = (Some((via as usize, arr, own, (via as usize) < vi)), false);
            }
            Leg::FromVia { via, to, dep, arr } => {
                let (pv, since, own, counted) = at_place.take().filter(|p| p.0 == via as usize).ok_or("from_via")?;
                let v = &q.via[pv];
                ok(dep >= since + v.stay, "from_via stay")?;
                vi += !counted as usize;
                if to == NONE {
                    ok(
                        li == n - 1 && arr == j.arr && vi == q.via.len().min(MAX_VIA) && v.to_dest == Some(arr - dep),
                        "from_via dest",
                    )?;
                } else {
                    ok(!(own && v.stops.contains(&to)) && walk_of(v.leave, to) == Some(arr - dep), "from_via walk")?;
                    ok(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "from_via->ride")?;
                    (at, ready) = (Some(to), arr + if n_rides > 0 { q.transfer_margin } else { 0 });
                    let next_dep = if let Some(Leg::Ride { dep, .. }) = j.legs.get(li + 1) { *dep } else { Secs::MIN };
                    advance_vias(&mut vi, &mut stay_until, to, arr, next_dep);
                }
                prev_was_ride = false;
            }
            Leg::Egress { from, dep, arr } => {
                let e = q.egress.iter().filter(|a| a.0 == from).map(|a| a.1).min().ok_or("egress")?;
                let after = if q.via.is_empty() { dep == last_arr } else { dep >= last_arr.max(stay_until) };
                ok(
                    li == n - 1 && prev_was_ride && Some(from) == at && after && arr - dep == e && arr == j.arr,
                    "egress",
                )?;
            }
        }
    }
    ok(
        matches!(j.legs[n - 1], Leg::Egress { .. } | Leg::FromVia { to: NONE, .. })
            && n_rides >= 1
            && j.transfers as usize == n_rides - 1
            && j.transfers <= q.max_transfers
            && vi == q.via.len().min(MAX_VIA),
        "summary",
    )
}

// --- low-level & scenario tests ---

#[test]
fn day_offsets_and_ceil_walk() {
    let at = |(y, m, d), off: i32| day_offsets(time::date_from_ymd(y, m, d).unwrap())[(off + MAX_DAY as i32) as usize];
    for (ymd, off, want) in [
        ((2027, 3, 27), 1, DAY - 3600),
        ((2027, 3, 28), -1, -(DAY - 3600)),
        ((2027, 3, 26), 2, 2 * DAY - 3600),
        ((2027, 10, 30), 1, DAY + 3600),
        ((2027, 10, 31), -1, -(DAY + 3600)),
    ] {
        assert_eq!(at(ymd, off), want);
    }
    assert_eq!(
        (-3..=3).map(|k| at((2027, 6, 15), k)).collect::<Vec<_>>(),
        (-3..=3).map(|k| k * DAY).collect::<Vec<_>>()
    );
    for speed in [0.06_f32, 0.5, 0.8, 1.0, 1.3, 1.4, 1.6, 2.0, 2.5] {
        for var_m in [0u16, 1, 2, 3, 7, 13, 100, 399, 400, 1300, 5000, 32767, 65535] {
            for fix_s in [0u16, 1, 3, 18, 50, 120, 65535] {
                assert_eq!(
                    plan::ceil_walk_secs(var_m, fix_s, speed),
                    walk_secs(var_m as f32, fix_s as f32, speed).ceil() as Secs
                );
            }
        }
    }
}

#[test]
fn direct_trip_and_bounds() {
    let w = net(
        3,
        &[
            (Mode::Bus, &[0, 1, 2], &[hm(8, 0), hm(8, 10), hm(8, 20)]),
            (Mode::Bus, &[0, 1, 2], &[hm(8, 30), hm(8, 40), hm(8, 50)]),
        ],
    );
    let js = w.pq(hm(8, 5), &[(0, 120)], &[(2, 60)]).run();
    assert_eq!(
        (js.len(), rides(&js[0]), js[0].dep, js[0].arr, js[0].transfers),
        (1, vec![(w.t(1), 0, 2)], hm(8, 28), hm(8, 51), 0)
    );
    assert_eq!(
        (js[0].legs[0], js[0].legs[2]),
        (
            Leg::Access { to: 0, dep: hm(8, 28), arr: hm(8, 30) },
            Leg::Egress { from: 2, dep: hm(8, 50), arr: hm(8, 51) }
        )
    );
    assert_eq!(rides0(&w.pq(hm(7, 58), &[(0, 120)], &[(2, 60)]).run()), vec![(w.t(0), 0, 2)]);
    let next = w.go(hm(9, 0), 0, 2);
    assert!(
        next.len() == 1
            && matches!(next[0].legs[1], Leg::Ride { date, dep, .. } if date == QD + 1 && dep == DAY + hm(8, 0))
    );
    for (acc, egr) in [(&[(999, 0)][..], &[(2, 0)][..]), (&[], &[(2, 0)]), (&[(0, 0)], &[])] {
        assert!(w.pq(0, acc, egr).run().is_empty());
    }
    assert!(w.q(hm(8, 0), 0, 2).date(D0 + 400).run().is_empty());
    for (from, win, max_arr, want) in [
        (hm(8, 5), 0, Some(hm(8, 51)), vec![hm(8, 51)]),
        (hm(8, 5), 0, Some(hm(8, 51) - 1), vec![]),
        (hm(7, 50), hm(1, 0), None, vec![hm(8, 21), hm(8, 51)]),
        (hm(7, 50), hm(1, 0), Some(hm(8, 50)), vec![hm(8, 21)]),
        (hm(7, 50), hm(1, 0), Some(Secs::MAX), vec![hm(8, 21), hm(8, 51)]),
        (hm(7, 50), hm(1, 0), Some(Secs::MIN), vec![]),
    ] {
        let got = w.pq(from, &[(0, 120)], &[(2, 60)]).win(win).max_arr(max_arr).run();
        assert_eq!(arrs(&got), want);
        if max_arr == Some(hm(8, 50)) {
            assert_eq!(rides0(&got), vec![(w.t(0), 0, 2)]);
        }
    }
    for (max_arr, want) in [(None, vec![hm(8, 21)]), (Some(hm(8, 21)), vec![hm(8, 21)]), (Some(hm(8, 21) - 1), vec![])]
    {
        assert_eq!(arrs(&w.pq(hm(7, 55), &[(0, 0)], &[(1, 900), (2, 60)]).max_arr(max_arr).run()), want);
    }
}

#[test]
fn transfers_margins_and_footpaths() {
    let w = net(
        3,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[1, 2], &[hm(8, 11), hm(8, 30)]),
            (Mode::Bus, &[1, 2], &[hm(8, 12), hm(8, 31)]),
        ],
    );
    let js = w.go(hm(7, 50), 0, 2);
    assert_eq!(
        (js.len(), js[0].transfers, js[0].legs[2], rides(&js[0])),
        (
            1,
            1,
            Leg::Transfer { from: 1, to: 1, dep: hm(8, 10), arr: hm(8, 10), var_m: 0, fix_s: 0, stay: 0 },
            vec![(w.t(0), 0, 1), (w.t(2), 0, 1)]
        )
    );
    assert_eq!(rides0(&w.q(hm(7, 50), 0, 2).margin(60).run())[1], (w.t(1), 0, 1));
    assert!(w.q(hm(7, 50), 0, 2).max_tr(0).run().is_empty());

    let w2 = net(
        4,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[2, 3], &[hm(8, 15), hm(8, 30)]),
            (Mode::Bus, &[2, 3], &[hm(8, 25), hm(8, 40)]),
        ],
    );
    let fp = footpaths(4, &[(1, 2, 260, 20)]);
    let js = w2.q(hm(7, 50), 0, 3).fp(&fp).margin(60).run();
    assert_eq!(
        (rides(&js[0])[1].0, js[0].legs[2]),
        (
            w2.t(1),
            Leg::Transfer { from: 1, to: 2, dep: hm(8, 10), arr: hm(8, 10) + 220, var_m: 260, fix_s: 20, stay: 0 }
        )
    );
    assert_eq!(rides0(&w2.q(hm(7, 50), 0, 3).fp(&fp).margin(60).walk(0.8, 900).run())[1].0, w2.t(2));
    assert!(w2.q(hm(7, 50), 0, 3).fp(&fp).margin(60).walk(0.8, 300).run().is_empty());
    assert!(
        w2.q(hm(7, 50), 0, 3).walk(2.0, 900).run().is_empty()
            && w2.q(hm(7, 50), 0, 3).fp(&Footpaths::default()).run().is_empty()
    );

    let w3 = net(5, &[(Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]), (Mode::Bus, &[3, 4], &[hm(9, 0), hm(9, 30)])]);
    assert!(w3.q(hm(7, 50), 0, 4).fp(&footpaths(5, &[(1, 2, 100, 0), (2, 3, 100, 0)])).run().is_empty());
    assert_eq!(w3.q(hm(7, 50), 0, 4).fp(&footpaths(5, &[(1, 1, 500, 0), (1, 3, 100, 0)])).run().len(), 1);
}

#[test]
fn a_journey_of_many_rides() {
    let mut b = Builder::new();
    let stops: Vec<_> = (0..=MAX_RIDES).map(|i| b.stop(&format!("S{i}"))).collect();
    let l = b.line("1", Mode::Bus);
    let chain: Vec<_> = (0..MAX_RIDES)
        .map(|i| b.trip_at(l, &[stops[i], stops[i + 1]], &[hm(18, 10 * i as i32), hm(18, 10 * i as i32 + 5)]))
        .collect();
    let tomorrow = b.trip_at(l, &[stops[0], stops[MAX_RIDES]], &[hm(30, 0), hm(31, 0)]);
    let w = World::new(b);
    let js = w.q(hm(17, 50), stops[0], stops[MAX_RIDES]).max_tr(u8::MAX).run();
    assert_eq!(
        (js.len(), rides(&js[0]), js[0].transfers as usize, js[0].arr, rides(&js[1])),
        (
            2,
            chain.iter().map(|&t| (w.t(t), 0, 1)).collect(),
            MAX_RIDES - 1,
            hm(18, 10 * (MAX_RIDES as i32 - 1) + 5),
            vec![(w.t(tomorrow), 0, 1)]
        )
    );
    assert_eq!(w.q(hm(17, 50), stops[0], stops[8]).max_tr(7).run()[0].transfers, 7);
    assert!(w.q(hm(17, 50), stops[0], stops[8]).max_tr(6).run().is_empty());
    assert_eq!(rides0(&w.q(hm(17, 50), stops[0], stops[MAX_RIDES]).max_tr(5).run()), vec![(w.t(tomorrow), 0, 1)]);
}

#[test]
fn access_late_penalties() {
    let w = net(
        3,
        &[
            (Mode::Bus, &[0, 2], &[hm(8, 10), hm(8, 50)]),
            (Mode::Bus, &[0, 2], &[hm(9, 10), hm(9, 50)]),
            (Mode::Rail, &[1, 2], &[hm(8, 25), hm(8, 35)]),
            (Mode::Rail, &[1, 2], &[hm(9, 40), hm(9, 50)]),
        ],
    );
    let js = w.pq(hm(8, 0), &[(0, 300), (1, 1500)], &[(2, 0)]).win(2 * 3600).late(&[0, 1800]).run();
    assert_eq!(
        js.iter().map(|j| (rides(j)[0].0, j.dep, j.arr)).collect::<Vec<_>>(),
        vec![(w.t(2), hm(7, 30), hm(8, 35)), (w.t(0), hm(8, 5), hm(8, 50)), (w.t(1), hm(9, 5), hm(9, 50))]
    );
    assert_eq!(js[0].legs[0], Leg::Access { to: 1, dep: hm(7, 30), arr: hm(8, 25) });
    assert!(w
        .pq(hm(8, 0), &[(0, 300), (1, 1500)], &[(2, 0)])
        .win(2 * 3600)
        .run()
        .iter()
        .any(|j| rides(j)[0].0 == w.t(3)));

    let w = net(
        3,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 5)]),
            (Mode::Rail, &[1, 2], &[hm(8, 10), hm(8, 30)]),
            (Mode::Rail, &[1, 2], &[hm(9, 10), hm(9, 30)]),
        ],
    );
    let got = rda(&w.pq(hm(8, 0), &[(0, 0), (1, 900)], &[(2, 0)]).win(3600).margin(0).late(&[1800, 0]).run());
    assert_eq!(
        got,
        vec![
            (vec![(w.t(0), 0, 1), (w.t(1), 0, 1)], hm(7, 30), hm(8, 30)),
            (vec![(w.t(2), 0, 1)], hm(8, 55), hm(9, 30))
        ]
    );

    let w =
        net(3, &[(Mode::Bus, &[0, 1], &[hm(11, 20), hm(11, 35)]), (Mode::Rail, &[1, 2], &[hm(12, 30), hm(12, 50)])]);
    let by_bus = vec![(vec![(w.t(0), 0, 1), (w.t(1), 0, 1)], hm(11, 15), hm(12, 50))];
    for (from, win, want) in [
        (hm(8, 0), 4 * 3600, by_bus.clone()),
        (hm(11, 0) + 1, 3599, by_bus),
        (hm(8, 0), 5 * 3600, vec![(vec![(w.t(1), 0, 1)], hm(11, 35), hm(12, 50))]),
    ] {
        assert_eq!(rda(&w.pq(from, &[(0, 300), (1, 1500)], &[(2, 0)]).win(win).late(&[0, 1800]).run()), want);
    }
}

#[test]
fn overnight_and_round_the_clock() {
    let mut b = Builder::new();
    let ([a, z], l, only_prev) = (b.stops(["A", "Z"]), b.line("N1", Mode::Bus), b.service(&[2]));
    let p = b.pattern(l, &[a, z]);
    let (night, day) = (b.trip_flat(p, only_prev, &[hm(24, 40), hm(25, 10)]), b.trip(p, &[hm(6, 0), hm(6, 30)]));
    let w = World::new(b);
    let js = w.go(hm(0, 30), a, z);
    assert_eq!(
        (js.len(), js[0].legs[1]),
        (
            1,
            Leg::Ride {
                trip: w.t(night),
                date: QD - 1,
                from_pos: 0,
                to_pos: 1,
                dep: hm(0, 40),
                arr: hm(1, 10),
                stay_seated: false,
                onboard: false
            }
        )
    );
    assert_eq!(
        (rides0(&w.go(hm(0, 45), a, z)), deps(&w.q(hm(0, 0), a, z).win(hm(7, 0)).run())),
        (vec![(w.t(day), 0, 1)], vec![hm(0, 40), hm(6, 0)])
    );
    assert!(
        matches!(w.q(hm(23, 50), a, z).date(QD - 1).run()[0].legs[1], Leg::Ride { date, dep, .. } if date == QD - 1 && dep == hm(24, 40))
    );

    let mut b = Builder::new();
    let ([a, m, z], l) = (b.stops(["A", "M", "Z"]), b.line("24h", Mode::Bus));
    let p = b.pattern(l, &[a, m, z]);
    let (ids, half) =
        (b.every(p, hm(5, 0), 3600, 25, &[0, 600, 1200]), b.trip(p, &[hm(29, 30), hm(29, 40), hm(29, 50)]));
    let w = World::new(b);
    assert!(
        matches!(w.go(hm(5, 20), m, z)[0].legs[1], Leg::Ride { trip, date, dep, .. } if trip == w.t(half) && date == QD - 1 && dep == hm(5, 40))
    );
    assert_eq!(w.go(hm(5, 5), m, z)[0].arr, hm(5, 20));
    let js = w.q(hm(3, 0), m, z).win(hm(3, 30)).run();
    assert_eq!(
        (deps(&js), rides(&js[1])[0].0),
        (vec![hm(3, 10), hm(4, 10), hm(5, 10), hm(5, 40), hm(6, 10)], w.t(ids[23]))
    );
    assert_eq!(
        w.rt.departures(&[m], QD, hm(5, 0), 4, None).iter().map(|e| (e.dep, e.date)).collect::<Vec<_>>(),
        vec![(hm(5, 10), QD), (hm(5, 10), QD - 1), (hm(5, 40), QD - 1), (hm(6, 10), QD)]
    );
}

#[test]
fn flags_modes_and_in_seat_continuation() {
    let mut b = Builder::new();
    let ([a, m, z], l) = (b.stops(["A", "M", "Z"]), b.line("1", Mode::Bus));
    let (fast, slow) = (b.pat(l, &[a, m, z], &[0, FLAG_NO_PICKUP | FLAG_NO_DROPOFF, 0]), b.pattern(l, &[a, m, z]));
    let (f, s) = (b.trip(fast, &[hm(8, 0), hm(8, 5), hm(8, 10)]), b.trip(slow, &[hm(8, 20), hm(8, 30), hm(8, 40)]));
    let w = World::new(b);
    for (o, d, want) in [(m, z, (w.t(s), 1, 2)), (a, m, (w.t(s), 0, 1)), (a, z, (w.t(f), 0, 2))] {
        assert_eq!(rides0(&w.go(hm(7, 0), o, d)), vec![want]);
    }

    let w = net(2, &[(Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 10)]), (Mode::Bus, &[0, 1], &[hm(8, 5), hm(8, 40)])]);
    let bm = Mode::Bus.bit() | Mode::Tram.bit();
    assert_eq!(
        (rides0(&w.go(hm(7, 50), 0, 1)), rides0(&w.q(hm(7, 50), 0, 1).modes(bm).run())),
        (vec![(w.t(0), 0, 1)], vec![(w.t(1), 0, 1)])
    );
    assert_eq!(w.q(hm(7, 50), 0, 1).modes(bm).win(3600).run().len(), 1);
    assert!(w.q(hm(7, 50), 0, 1).modes(Mode::Boat.bit()).win(3600).run().is_empty());

    let mut b = Builder::new();
    let ([a, x, y, z], l, other_day) = (b.stops(["A", "X", "Y", "Z"]), b.line("1", Mode::Rail), b.service(&[0]));
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, y, z]));
    let (t1, t2, later, t3) = (
        b.trip(p1, &[hm(8, 0), hm(8, 30)]),
        b.trip(p2, &[hm(8, 31), hm(8, 45), hm(9, 0)]),
        b.trip(p2, &[hm(9, 31), hm(9, 45), hm(10, 0)]),
        b.trip(p1, &[hm(8, 50), hm(9, 30)]),
    );
    b.cont(t1, t2, NONE);
    b.cont(t3, later, other_day);
    let w = World::new(b);
    let js = w.go(hm(7, 0), a, z);
    assert_eq!(
        (js.len(), js[0].transfers, &js[0].legs[1..3]),
        (
            1,
            0,
            &[
                Leg::Ride {
                    trip: w.t(t1),
                    date: QD,
                    from_pos: 0,
                    to_pos: 1,
                    dep: hm(8, 0),
                    arr: hm(8, 30),
                    stay_seated: false,
                    onboard: false
                },
                Leg::Ride {
                    trip: w.t(t2),
                    date: QD,
                    from_pos: 0,
                    to_pos: 2,
                    dep: hm(8, 31),
                    arr: hm(9, 0),
                    stay_seated: true,
                    onboard: false
                },
            ][..]
        )
    );
    assert_eq!(w.q(hm(7, 0), a, z).max_tr(0).run().len(), 1);
    let js = w.go(hm(8, 10), a, z);
    // The 08:50 continuation is inactive today. Tomorrow's 08:00 is the next through ride.
    assert_eq!(dat(&js), [(DAY + hm(8, 0), DAY + hm(9, 0), 0)]);
    assert_eq!(rides0(&js), [(w.t(t1), 0, 1), (w.t(t2), 0, 2)]);
    assert_eq!(w.pq(hm(7, 0), &[(a, 0)], &[(y, 30)]).win(hm(2, 0)).run()[0].arr, hm(8, 45) + 30);
    assert_eq!(
        rides0(&w.go_live(hm(7, 0), a, z, &TestLive::cancelled(QD, w.t(t2)))),
        vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)]
    );
}

#[test]
fn faster_transfer_when_the_first_bus_loses_time_after_boarding() {
    let mut b = Builder::new();
    let [o, a, m, z] = b.stops(["Origin", "Change", "Middle", "End"]);
    let train = b.line("S", Mode::Rail);
    let bus = b.line("1", Mode::Bus);
    let feeder = b.pattern(train, &[o, a]);
    let run = b.trip(feeder, &[hm(7, 50), hm(7, 59)]);
    let p = b.pattern(bus, &[a, m, z]);
    let ids = b.every(p, hm(8, 0), 180, 6, &[0, 300, 600]);
    let w = World::new(b);
    let mut live = TestLive::default();
    // Even the fifth later departure must be considered when the others lose time downstream.
    for id in &ids[..5] {
        live.delay(QD, w.t(*id), 3, 1, 20 * 60);
    }
    live.index(w.tt());
    // The 07:59 arrival plus one minute leaves all six buses boardable.
    let ob = Onboard { trip: w.t(run), date: QD, next_pos: 1 };
    for q in [w.q(hm(7, 49), o, z), w.q(hm(7, 55), o, z).ob(Some(ob)), w.q(hm(8, 0), a, z)] {
        let js = q.margin(60).live(&live).run();
        assert_eq!(js[0].arr, hm(8, 25));
        assert_eq!(rides(&js[0]).last(), Some(&(w.t(ids[5]), 0, 2)));
    }
}

#[test]
fn overtaking_in_both_directions_in_the_timetable() {
    let w = net(
        2,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[0, 1], &[hm(8, 2), hm(8, 12)]),
            (Mode::Bus, &[0, 1], &[hm(8, 4), hm(8, 14)]),
        ],
    );
    let best = |live: &mut TestLive| {
        live.index(w.tt());
        rides0(&w.go_live(hm(8, 1), 0, 1, live))[0].0
    };
    // The 08:02 leaves first, but the 08:00 leaves at 08:03 and recovers.
    let mut late = TripLive::with_stops(2);
    late.set_dep_delay(0, 180);
    let mut live = TestLive::one(QD, w.t(0), late);
    assert_eq!(best(&mut live), w.t(0));
    // The 08:04 can win by running early downstream, unless it skips the exit.
    live.delay(QD, w.t(2), 2, 1, -EARLY_SLACK);
    assert_eq!(best(&mut live), w.t(2));
    live.skip(QD, w.t(2), 2, 1);
    assert_eq!(best(&mut live), w.t(0));
    live.cancel(QD, w.t(0));
    assert_eq!(best(&mut live), w.t(1));
}

// With the same snapshot and preferences, compare both planners to getting
// off at every remaining stop and exhaustively trying all onward rides.
// Sample the feeder independently of the router so missing trips count too.
#[test]
fn faster_transfer_random_intermediate_stops() {
    let (mut checked, mut changes, mut walked, mut improved) = (0, 0, 0, 0);
    let mut newly_catchable = 0;
    for seed in 1..=32 {
        let (world, fps) = gen_world(seed + 1500, false, false);
        let fp = &fps[0];
        let tt = world.tt();
        let mut rng = Rng(seed * 89 + 11);
        let mut live = gen_live(&mut rng, tt, &(D0 + 1..D0 + 8).collect::<Vec<_>>(), false);
        live.index(tt);
        let feeders: Vec<_> = (0..tt.trips.len() as TripIdx)
            .filter(|&t| {
                let pat = tt.trips[t as usize].pattern;
                tt.trip_active(t, QD)
                    && tt.pattern_stops(pat).len() >= 3
                    && tt.pattern_flags(pat)[0] & FLAG_NO_PICKUP == 0
                    && (hm(5, 0)..hm(18, 0)).contains(&tt.dep(t, 0))
                    && !live.trip(QD, t).is_some_and(|l| l.is_skipped(0))
            })
            .collect();
        if feeders.is_empty() {
            continue;
        }
        for case_id in 0..16 {
            let trip = feeders[rng.below(feeders.len() as u64) as usize];
            let pat = tt.trips[trip as usize].pattern;
            let stops = tt.pattern_stops(pat);
            let mut case = random_case(&mut rng, tt.stops.len());
            case.date = QD;
            case.modes |= tt.trip_line(trip).mode.bit();
            case.max_transfers = rng.range(1, 3) as u8;
            let access = [(stops[0], rng.range(0, 600))];
            let mut scheduled = INF;
            for snapshot in [None, Some(&live as &dyn LiveView)] {
                let mut q = Query { live: snapshot, ..case.q(fp) };
                let dep = live_times(tt, &q, trip, QD, 0, 0).1;
                let by = dep + hm(4, 0);
                q.from = dep;
                q.max_arr = Some(by);
                q.onboard = Some(Onboard { trip, date: QD, next_pos: 1 });
                // The first boarding after getting off counts as one change.
                // Each reachable boarding point gets its earliest ready time.
                let mut ready = Vec::new();
                let mut direct = INF;
                for (i, &s) in stops.iter().enumerate().skip(1) {
                    let (arr, _, skip) = live_times(tt, &q, trip, QD, 0, i);
                    if skip || tt.pattern_flags(pat)[i] & FLAG_NO_DROPOFF != 0 {
                        continue;
                    }
                    for &(_, secs) in q.egress.iter().filter(|e| e.0 == s) {
                        direct = direct.min(arr + secs);
                    }
                    let offset = arr - dep + q.transfer_margin;
                    ready.push((s, offset));
                    for (to, v, f) in fp.from(s) {
                        let walk = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
                        if walk <= q.max_walk {
                            ready.push((to, offset + walk));
                        }
                    }
                }
                let onward = Query { onboard: None, access: &ready, max_transfers: q.max_transfers - 1, ..q };
                let split = oracle(tt, &onward, dep, INF - 100_000);
                let best = direct.min(split.last().map_or(INF, |x| x.1));
                let expected = if best <= by { best } else { INF };
                let js = world.plan(&q);
                let got = js.iter().map(|j| j.arr).min().unwrap_or(INF);
                let context = format!("seed={seed} case={case_id} trip={trip} live={}", snapshot.is_some());
                assert_eq!(got, expected, "on board {context}");
                // A fresh search starting at the change must never beat the on-board search.
                for &(stop, offset) in &ready {
                    let from_stop = Query { from: dep + offset, access: &[(stop, 0)], ..onward };
                    let fresh = world.plan(&from_stop).iter().map(|j| j.arr).min().unwrap_or(INF);
                    assert!(got <= fresh, "on board {got} missed fresh search {fresh} at stop {stop} for {context}");
                }
                if snapshot.is_none() {
                    scheduled = expected;
                }
                if expected == INF {
                    continue;
                }
                let origin = Query { onboard: None, access: &access, from: dep - access[0].1, window: 3600, ..q };
                let full = world.plan(&origin).iter().map(|j| j.arr).min().unwrap_or(INF);
                assert!(full <= got, "origin {full} missed on-board arrival {got} for {context}");
                checked += 1;
                if expected < direct {
                    changes += 1;
                    let j = js.iter().find(|j| j.arr == expected).unwrap();
                    let [Leg::Ride { to_pos, .. }, Leg::Transfer { from, to, dep, arr, .. }, Leg::Ride { trip: next, date, from_pos, .. }, ..] =
                        j.legs.as_slice()
                    else {
                        panic!("missing transfer for {context}: {j:?}");
                    };
                    walked += usize::from(from != to);
                    if snapshot.is_some() {
                        // A faster arrival alone doesn't imply a newly possible transfer.
                        let ready_at = tt.arr(trip, *to_pos as usize) + (arr - dep) + q.transfer_margin;
                        let leaves = tt.dep(*next, *from_pos as usize) + day_shift(&q, *date);
                        newly_catchable += usize::from(ready_at > leaves);
                        improved += usize::from(expected < scheduled);
                    }
                }
            }
        }
    }
    println!("{checked} reachable searches, {changes} faster changes, {walked} with a walk, {improved} earlier with live times");
    println!("{newly_catchable} winning changes made possible by live updates");
    assert!(checked > 300 && changes > 100 && walked > 10 && improved > 0 && newly_catchable > 0);
}

#[test]
fn live_delays_cancellations_and_overtaking() {
    let w = net(
        3,
        &[
            (Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Rail, &[1, 2], &[hm(8, 9), hm(8, 30)]),
            (Mode::Rail, &[1, 2], &[hm(8, 15), hm(8, 36)]),
            (Mode::Rail, &[1, 2], &[hm(8, 45), hm(9, 6)]),
        ],
    );
    assert_eq!(rides0(&w.go(hm(7, 50), 0, 2))[1].0, w.t(2));
    let js = w.go_live(hm(7, 50), 0, 2, &TestLive::delayed(QD, w.t(0), 2, 0, 360));
    assert_eq!((rides(&js[0])[1].0, js[0].dep), (w.t(3), hm(8, 6)));
    assert!(matches!(js[0].legs[1], Leg::Ride { dep, arr, .. } if dep == hm(8, 6) && arr == hm(8, 16)));
    let js = w.go_live(hm(7, 50), 0, 2, &TestLive::delayed(QD, w.t(1), 2, 0, 300));
    assert_eq!((rides(&js[0])[1].0, js[0].arr), (w.t(1), hm(8, 35)));
    assert_eq!(rides0(&w.go_live(hm(7, 50), 0, 2, &TestLive::delayed(QD + 1, w.t(0), 2, 0, 360)))[1].0, w.t(2));

    let w = net(
        3,
        &[
            (Mode::Tram, &[0, 1, 2], &[hm(8, 0), hm(8, 10), hm(8, 20)]),
            (Mode::Tram, &[0, 1, 2], &[hm(8, 30), hm(8, 40), hm(8, 50)]),
        ],
    );
    let (lc, ls2, ls1) =
        (TestLive::cancelled(QD, w.t(0)), TestLive::skipped(QD, w.t(0), 3, 2), TestLive::skipped(QD, w.t(0), 3, 1));
    for (o, d, live, want) in [
        (0, 2, &lc, (w.t(1), 0, 2)),
        (0, 2, &ls2, (w.t(1), 0, 2)),
        (0, 1, &ls2, (w.t(0), 0, 1)),
        (1, 2, &ls1, (w.t(1), 1, 2)),
    ] {
        assert_eq!(rides0(&w.go_live(hm(7, 50), o, d, live)), vec![want]);
    }
    let js = w.q(hm(7, 50), 1, 2).live(&ls1).win(hm(1, 0)).run();
    assert_eq!((js.len(), rides(&js[0])), (1, vec![(w.t(1), 1, 2)]));

    let mut b = Builder::new();
    let ([o, a, z], l) = (b.stops(["O", "A", "Z"]), b.line("1", Mode::Bus));
    b.trip_at(l, &[o, a], &[hm(8, 0), hm(8, 21)]);
    let p = b.pattern(l, &[a, z]);
    let ids = b.every(p, hm(8, 0), 600, 6, &[0, 900]);
    let w = World::new(b);
    let live = TestLive::delayed(QD, w.t(ids[0]), 2, 0, 1500);
    assert_eq!(rides0(&w.go_live(hm(8, 5), a, z, &live)), vec![(w.t(ids[1]), 0, 1)]);
    let js = w.go_live(hm(8, 22), a, z, &live);
    assert_eq!((rides(&js[0]), js[0].dep, js[0].arr), (vec![(w.t(ids[0]), 0, 1)], hm(8, 25), hm(8, 40)));
    let js = w.q(hm(8, 0), a, z).live(&live).win(hm(0, 31)).run();
    assert_eq!(
        (deps(&js), rides(&js[2])),
        (vec![hm(8, 10), hm(8, 20), hm(8, 25), hm(8, 30)], vec![(w.t(ids[0]), 0, 1)])
    );
    let js = w.go_live(hm(7, 55), o, z, &live);
    assert_eq!((rides(&js[0])[1], js[0].arr), ((w.t(ids[0]), 0, 1), hm(8, 40)));
}

#[test]
fn onboard_start_bounds_and_continuation() {
    let w = net(
        5,
        &[
            (Mode::Rail, &[0, 1, 2, 3], &[hm(8, 0), hm(8, 20), hm(8, 40), hm(9, 0)]),
            (Mode::Rail, &[2, 4], &[hm(8, 41), hm(9, 0)]),
            (Mode::Rail, &[2, 4], &[hm(8, 50), hm(9, 9)]),
        ],
    );
    let ob = Some(Onboard { trip: w.t(0), date: QD, next_pos: 1 });
    let js = w.pq(hm(8, 12), &[(4, 0)], &[(3, 45)]).ob(ob).run();
    assert_eq!(
        (js.len(), js[0].legs.len(), js[0].dep, js[0].arr, js[0].transfers),
        (1, 2, hm(8, 12), hm(9, 0) + 45, 0)
    );
    assert_eq!(
        js[0].legs[0],
        Leg::Ride {
            trip: w.t(0),
            date: QD,
            from_pos: 1,
            to_pos: 3,
            dep: hm(8, 12),
            arr: hm(9, 0),
            stay_seated: false,
            onboard: true
        }
    );
    let js = w.pq(hm(8, 12), &[], &[(1, 0)]).ob(ob).run();
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(0), 1, 1)], hm(8, 20)));
    assert!(w.pq(hm(8, 12), &[], &[(0, 0)]).ob(ob).run().is_empty());
    let js = w.pq(hm(8, 12), &[], &[(4, 0)]).ob(ob).run();
    assert_eq!((rides(&js[0]), js[0].transfers), (vec![(w.t(0), 1, 2), (w.t(2), 0, 1)], 1));
    assert!(matches!(js[0].legs[1], Leg::Transfer { from: 2, to: 2, .. }));
    assert!(w.pq(hm(8, 12), &[], &[(4, 0)]).ob(ob).max_tr(0).run().is_empty());
    for (dest, egr_s, arr) in [(3, 45, hm(9, 0) + 45), (4, 0, hm(9, 9))] {
        assert_eq!(arrs(&w.pq(hm(8, 12), &[], &[(dest, egr_s)]).ob(ob).max_arr(Some(arr)).run()), vec![arr]);
        assert!(w.pq(hm(8, 12), &[], &[(dest, egr_s)]).ob(ob).max_arr(Some(arr - 1)).run().is_empty());
    }
    let live = TestLive::delayed(QD, w.t(0), 4, 1, 540);
    let js = w.pq(hm(8, 12), &[], &[(4, 0)]).ob(ob).live(&live).run();
    assert!(matches!(js[0].legs[0], Leg::Ride { arr, onboard: true, .. } if arr == hm(8, 49)));
    assert!(matches!(js[0].legs[2], Leg::Ride { trip, date, .. } if trip == w.t(1) && date == QD + 1));
    let js = w.pq(hm(8, 12) - DAY, &[], &[(3, 0)]).date(QD + 1).ob(ob).run();
    assert!(js[0].arr == hm(9, 0) - DAY && matches!(js[0].legs[0], Leg::Ride { date, .. } if date == QD));
    let js = w.pq(hm(8, 30), &[], &[(1, 0)]).ob(ob).run();
    assert_eq!((js[0].dep, js[0].arr), (hm(8, 30), hm(8, 30)));
    for bad in [Onboard { trip: w.t(0), date: QD, next_pos: 9 }, Onboard { trip: 999, date: QD, next_pos: 0 }] {
        assert!(w.pq(hm(8, 12), &[], &[(3, 0)]).ob(Some(bad)).run().is_empty());
    }

    let mut b = Builder::new();
    let ([a, x, z], l) = (b.stops(["A", "X", "Z"]), b.line("S1", Mode::Rail));
    let (t1, t2) = (b.trip_at(l, &[a, x], &[hm(8, 0), hm(8, 30)]), b.trip_at(l, &[x, z], &[hm(8, 31), hm(9, 0)]));
    b.cont(t1, t2, NONE);
    let w = World::new(b);
    let js = w.pq(hm(8, 5), &[], &[(z, 0)]).ob(Some(Onboard { trip: w.t(t1), date: QD, next_pos: 1 })).max_tr(0).run();
    assert_eq!(
        (js.len(), &js[0].legs[..2]),
        (
            1,
            &[
                Leg::Ride {
                    trip: w.t(t1),
                    date: QD,
                    from_pos: 1,
                    to_pos: 1,
                    dep: hm(8, 5),
                    arr: hm(8, 30),
                    stay_seated: false,
                    onboard: true
                },
                Leg::Ride {
                    trip: w.t(t2),
                    date: QD,
                    from_pos: 0,
                    to_pos: 1,
                    dep: hm(8, 31),
                    arr: hm(9, 0),
                    stay_seated: true,
                    onboard: false
                },
            ][..]
        )
    );
}

#[test]
fn range_pareto_and_multi_ends() {
    let mut b = Builder::new();
    let ([a, x, z], l) = (b.stops(["A", "X", "Z"]), b.line("1", Mode::Bus));
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (f, c) = (b.every(p1, hm(8, 0), 600, 13, &[0, 600]), b.every(p2, hm(8, 30), 1800, 4, &[0, 1200]));
    let w = World::new(b);
    let got: Vec<_> = w
        .pq(hm(7, 50), &[(a, 180)], &[(z, 0)])
        .win(hm(2, 0))
        .run()
        .iter()
        .map(|j| (j.dep, j.arr, rides(j)[0].0, rides(j)[1].0))
        .collect();
    assert_eq!(
        got,
        vec![
            (hm(8, 7), hm(8, 50), w.t(f[1]), w.t(c[0])),
            (hm(8, 37), hm(9, 20), w.t(f[4]), w.t(c[1])),
            (hm(9, 7), hm(9, 50), w.t(f[7]), w.t(c[2])),
            (hm(9, 37), hm(10, 20), w.t(f[10]), w.t(c[3])),
            (hm(9, 47), DAY + hm(8, 50), w.t(f[11]), w.t(c[0])),
        ]
    );
    for (win, want) in
        [(hm(0, 46), vec![(hm(8, 7), hm(8, 50)), (hm(8, 27), hm(9, 20))]), (hm(0, 16), vec![(hm(7, 57), hm(8, 50))])]
    {
        assert_eq!(
            w.pq(hm(7, 50), &[(a, 180)], &[(z, 0)]).win(win).run().iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(),
            want
        );
    }
    let js = w.pq(hm(7, 50), &[(a, 180)], &[(z, 0)]).run();
    assert_eq!((js.len(), js[0].dep, js[0].arr, rides(&js[0])[0].0), (1, hm(7, 57), hm(8, 50), w.t(f[0])));

    let mut b = Builder::new();
    let ([a, x, z], lb, lr) = (b.stops(["A", "X", "Z"]), b.line("B", Mode::Bus), b.line("R", Mode::Rail));
    let (direct, p1, p2) = (b.pattern(lb, &[a, z]), b.pattern(lr, &[a, x]), b.pattern(lr, &[x, z]));
    let (d, r1, r2) = (
        b.every(direct, hm(8, 0), 3600, 3, &[0, 3600]),
        b.every(p1, hm(8, 5), 3600, 3, &[0, 900]),
        b.every(p2, hm(8, 25), 3600, 3, &[0, 900]),
    );
    let w = World::new(b);
    let js = w.go(hm(7, 55), a, z);
    assert_eq!(
        (js.len(), js[0].dep, js[0].arr, js[0].transfers, rides(&js[0])),
        (2, hm(8, 0), hm(9, 0), 0, vec![(w.t(d[0]), 0, 1)])
    );
    assert_eq!(
        (js[1].dep, js[1].arr, js[1].transfers, rides(&js[1])),
        (hm(8, 5), hm(8, 40), 1, vec![(w.t(r1[0]), 0, 1), (w.t(r2[0]), 0, 1)])
    );
    assert_eq!(
        dat(&w.q(hm(7, 55), a, z).win(hm(2, 0)).run()),
        vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1), (hm(9, 0), hm(10, 0), 0), (hm(9, 5), hm(9, 40), 1)]
    );
    assert_eq!(w.q(hm(7, 55), a, z).win(hm(2, 0)).max_tr(0).run().len(), 2);
    for (win, max_tr, arr, want) in [
        (0, 5, hm(8, 40), vec![(hm(8, 5), hm(8, 40), 1)]),
        (0, 0, hm(8, 40), vec![]),
        (0, 0, hm(9, 0), vec![(hm(8, 0), hm(9, 0), 0)]),
        (0, 5, hm(9, 0), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1)]),
        (hm(2, 0), 5, hm(9, 40), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1), (hm(9, 5), hm(9, 40), 1)]),
    ] {
        assert_eq!(dat(&w.q(hm(7, 55), a, z).win(win).max_tr(max_tr).max_arr(Some(arr)).run()), want);
    }

    let mut b = Builder::new();
    let ([a1, a2, z1, z2], l) = (b.stops(["A1", "A2", "Z1", "Z2"]), b.line("1", Mode::Bus));
    let p = b.pattern(l, &[a1, a2, z1, z2]);
    let t = b.every(p, hm(8, 0), 1200, 4, &[0, 300, 900, 1200]);
    let w = World::new(b);
    let js = w.pq(hm(7, 0), &[(a1, 60), (a2, 180), (a2, 500)], &[(z1, 600), (z2, 60)]).win(hm(1, 30)).run();
    assert_eq!(
        (js.len(), rides(&js[0]), js[0].dep, js[0].arr, js[1].dep),
        (2, vec![(w.t(t[0]), 1, 3)], hm(8, 2), hm(8, 21), hm(8, 22))
    );

    let mut b = Builder::new();
    let ([h, o, z], l10, l17) = (b.stops(["H", "O", "Z"]), b.line("10", Mode::Bus), b.line("17", Mode::Bus));
    let p = b.pattern(l10, &[h, o, z]);
    b.every(p, hm(8, 3), 600, 3, &[0, 120, 1200]);
    b.trip_at(l17, &[o, h], &[hm(8, 17), hm(8, 18)]);
    let w = World::new(b);
    let js = w.q(hm(8, 0), o, z).margin(60).win(hm(0, 20)).run();
    assert_eq!(js.iter().map(|j| (j.dep, j.transfers)).collect::<Vec<_>>(), vec![(hm(8, 5), 0), (hm(8, 15), 0)]);
    assert_eq!(w.q(hm(8, 0), o, z).margin(60).win(hm(0, 25)).run().len(), 3);
}

#[test]
fn clock_change_nights_and_continuation() {
    let all = BBox { min: LatLon::from_xy(-1000.0, -1000.0), max: LatLon::from_xy(11_000.0, 1000.0) };
    for ((y, m, d), dep_sun, q_dep, q_plan, q_empty, check_veh) in [
        ((2027, 3, 27), hm(1, 30), hm(0, 15), hm(1, 0), hm(1, 35), true),
        ((2027, 10, 30), hm(23, 30) - DAY, hm(22, 0) - DAY, hm(22, 0) - DAY, hm(0, 0), false),
    ] {
        let sat = time::date_from_ymd(y, m, d).unwrap();
        let mut b = Builder::new();
        b.tt.start_date = sat - 2;
        let (a, z, l, third) =
            (b.stop_at("A", 0.0, 0.0), b.stop_at("Z", 10_000.0, 0.0), b.line("N", Mode::Bus), b.service(&[2]));
        let p = b.pattern(l, &[a, z]);
        let t = b.trip_flat(p, third, &[hm(24, 30), hm(24, 50)]);
        let (w, sun) = (World::new(b), sat + 1);
        assert_eq!(time::to_unix(sat, hm(24, 30)), time::to_unix(sun, dep_sun));
        assert_eq!(
            w.rt.departures(&[a], sun, q_dep, 3, None).iter().map(|e| (e.trip, e.date, e.dep)).collect::<Vec<_>>(),
            vec![(w.t(t), sat, dep_sun)]
        );
        let js = w.q(q_plan, a, z).date(sun).run();
        assert_eq!((js.len(), js[0].dep, js[0].arr), (1, dep_sun, dep_sun + 1200));
        assert!(
            matches!(js[0].legs[1], Leg::Ride { date, dep, arr, .. } if date == sat && dep == dep_sun && arr == dep_sun + 1200)
        );
        assert!(w.rt.departures(&[a], sun, q_empty, 3, None).is_empty());
        if check_veh {
            assert_eq!(
                w.rt.vehicles(&all, sun, hm(1, 40), None),
                vec![VehicleSeg { trip: w.t(t), date: sat, pos: 0, dwell: false, dep: hm(1, 30), arr: hm(1, 50) }]
            );
            assert_eq!(
                w.rt.departures(&[a], sat, hm(24, 0), 3, None).iter().map(|e| e.dep).collect::<Vec<_>>(),
                vec![hm(24, 30)]
            );
        }
    }

    let sat = time::date_from_ymd(2027, 3, 27).unwrap();
    let mut b = Builder::new();
    b.tt.start_date = sat - 2;
    let ([a, x, z], l, on_sat, on_sun) =
        (b.stops(["A", "X", "Z"]), b.line("N", Mode::Rail), b.service(&[2]), b.service(&[3]));
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (t1, early, real) = (
        b.trip_flat(p1, on_sat, &[hm(23, 30), hm(24, 30)]),
        b.trip_flat(p2, on_sun, &[hm(0, 35), hm(1, 0)]),
        b.trip_flat(p2, on_sun, &[hm(1, 31), hm(2, 0)]),
    );
    b.cont(t1, early, NONE);
    b.cont(t1, real, NONE);
    let w = World::new(b);
    let js = w.q(hm(23, 0), a, z).date(sat).run();
    assert_eq!(
        (js.len(), js[0].transfers, js[0].legs[2]),
        (
            1,
            0,
            Leg::Ride {
                trip: w.t(real),
                date: sat + 1,
                from_pos: 0,
                to_pos: 1,
                dep: hm(24, 31),
                arr: hm(25, 0),
                stay_seated: true,
                onboard: false
            }
        )
    );
}

#[test]
fn departures_vehicles_ids_and_crowfly() {
    let mut b = Builder::new();
    let ([a, a2, z], l, prev_only) = (b.stops(["A", "A2", "Z"]), b.line("1", Mode::Bus), b.service(&[2]));
    let (p, p2, p3) = (b.pattern(l, &[a, z]), b.pat(l, &[z, a2, a], &[0, FLAG_NO_PICKUP, 0]), b.pattern(l, &[a2, z]));
    let t = b.every(p, hm(8, 0), 600, 4, &[0, 600]);
    b.trip(p2, &[hm(8, 1), hm(8, 2), hm(8, 3)]);
    let (other, night) = (b.trip(p3, &[hm(8, 15), hm(8, 30)]), b.trip_flat(p, prev_only, &[hm(31, 55), hm(32, 30)]));
    let w = World::new(b);
    let ev = w.rt.departures(&[a, a2, a], QD, hm(7, 50), 4, None);
    assert_eq!(
        ev.iter().map(|e| (e.trip, e.stop, e.dep, e.date)).collect::<Vec<_>>(),
        vec![
            (w.t(night), a, hm(7, 55), QD - 1),
            (w.t(t[0]), a, hm(8, 0), QD),
            (w.t(t[1]), a, hm(8, 10), QD),
            (w.t(other), a2, hm(8, 15), QD)
        ]
    );
    assert!(ev.iter().all(|e| e.pos == 0 && e.live_dep == e.dep && !e.cancelled));
    assert_eq!(
        w.rt.departures(&[a], QD, hm(8, 25), 5, None).iter().map(|e| (e.dep, e.date)).collect::<Vec<_>>(),
        vec![
            (hm(8, 30), QD),
            (DAY + hm(8, 0), QD + 1),
            (DAY + hm(8, 10), QD + 1),
            (DAY + hm(8, 20), QD + 1),
            (DAY + hm(8, 30), QD + 1)
        ]
    );
    assert!(
        w.rt.departures(&[a], QD, hm(8, 0), 0, None).is_empty()
            && w.rt.departures(&[z], QD, hm(8, 0), 3, None).iter().all(|e| e.stop == z)
    );
    let mut live = TestLive::delayed(QD, w.t(t[0]), 2, 0, 720);
    live.cancel(QD, w.t(t[2]));
    let got: Vec<_> =
        w.rt.departures(&[a], QD, hm(8, 5), 4, Some(&live))
            .iter()
            .map(|e| (e.trip, e.dep, e.live_dep, e.cancelled))
            .collect();
    assert_eq!(
        got,
        vec![
            (w.t(t[1]), hm(8, 10), hm(8, 10), false),
            (w.t(t[0]), hm(8, 0), hm(8, 12), false),
            (w.t(t[2]), hm(8, 20), hm(8, 20), true),
            (w.t(t[3]), hm(8, 30), hm(8, 30), false)
        ]
    );

    let mut b = Builder::new();
    let (a, m, z) = (b.stop_at("A", 0.0, 0.0), b.stop_at("M", 10_000.0, 0.0), b.stop_at("Z", 20_000.0, 0.0));
    let (l, prev_only) = (b.line("1", Mode::Rail), b.service(&[2]));
    let p = b.pattern(l, &[a, m, z]);
    let t0 = b.trip_on(p, 0, &[(hm(8, 0), hm(8, 0)), (hm(8, 10), hm(8, 14)), (hm(8, 30), hm(8, 30))]);
    let t1 = b.trip_on(p, 0, &[(hm(8, 20), hm(8, 20)), (hm(8, 30), hm(8, 34)), (hm(8, 50), hm(8, 50))]);
    let night = b.trip_on(p, prev_only, &[(hm(32, 0), hm(32, 0)), (hm(32, 10), hm(32, 14)), (hm(32, 40), hm(32, 40))]);
    let w = World::new(b);
    let bb = |x0, y0, x1, y1| BBox { min: LatLon::from_xy(x0, y0), max: LatLon::from_xy(x1, y1) };
    let (all, mid, off) = (
        bb(-1000.0, -1000.0, 21_000.0, 1000.0),
        bb(14_000.0, -50.0, 15_000.0, 50.0),
        bb(14_000.0, 500.0, 15_000.0, 900.0),
    );
    let seg = |trip, date, pos, dwell, dep, arr| VehicleSeg { trip, date, pos, dwell, dep, arr };
    let vkey = |mut v: Vec<VehicleSeg>| {
        v.sort_by_key(|s| s.trip);
        v
    };
    assert_eq!(
        vkey(w.rt.vehicles(&all, QD, hm(8, 5), None)),
        vkey(vec![
            seg(w.t(t0), QD, 0, false, hm(8, 0), hm(8, 10)),
            seg(w.t(night), QD - 1, 0, false, hm(8, 0), hm(8, 10))
        ])
    );
    let v = w.rt.vehicles(&all, QD, hm(8, 12), None);
    assert!(v.len() == 2 && v.iter().all(|s| s.dwell && s.pos == 1 && s.dep == hm(8, 14)));
    assert_eq!(
        sorted(w.rt.vehicles(&all, QD, hm(8, 25), None).iter().map(|s| (s.trip, s.pos, s.dwell)).collect()),
        sorted(vec![(w.t(t0), 1, false), (w.t(t1), 0, false), (w.t(night), 1, false)])
    );
    assert_eq!(
        sorted(w.rt.vehicles(&mid, QD, hm(8, 25), None).iter().map(|s| s.trip).collect()),
        sorted(vec![w.t(t0), w.t(night)])
    );
    assert!(w.rt.vehicles(&off, QD, hm(8, 25), None).is_empty() && w.rt.vehicles(&mid, QD, hm(8, 12), None).is_empty());
    assert!(w.rt.vehicles(&all, QD, hm(7, 0), None).is_empty() && w.rt.vehicles(&all, QD, hm(9, 30), None).is_empty());
    let mut live = TestLive::delayed(QD, w.t(t0), 3, 0, 1200);
    live.cancel(QD, w.t(t1));
    assert_eq!(
        vkey(w.rt.vehicles(&all, QD, hm(8, 25), Some(&live))),
        vkey(vec![
            seg(w.t(t0), QD, 0, false, hm(8, 20), hm(8, 30)),
            seg(w.t(night), QD - 1, 1, false, hm(8, 14), hm(8, 40))
        ])
    );
    assert_eq!(w.rt.vehicles(&all, QD, hm(8, 45), Some(&live)), vec![seg(w.t(t0), QD, 1, false, hm(8, 34), hm(8, 50))]);

    let mut b = Builder::new();
    let ([a, z], l) = (b.stops(["A", "Z"]), b.line("1", Mode::Bus));
    let p = b.pattern(l, &[a, z]);
    let ids = b.every(p, hm(8, 0), 600, 7, &[0, 600]);
    let w = World::new(b);
    for (i, &id) in ids.iter().enumerate() {
        assert_eq!(w.rt.find_trip(&format!("trip{i}")), Some(w.t(id)));
    }
    assert_eq!((w.rt.find_trip("trip7"), w.rt.find_trip("")), (None, None));
    assert_eq!(
        (sorted(w.rt.find_sjyid("ch:1:sjyid:1").to_vec()), w.rt.find_sjyid("ch:1:sjyid:3")),
        (vec![w.t(ids[2]), w.t(ids[3])], &[w.t(ids[6])][..])
    );
    assert!(w.rt.find_sjyid("ch:1:sjyid:9").is_empty() && w.rt.find_sjyid("").is_empty());

    let mut b = Builder::new();
    let s: Vec<_> = [(0.0, 0.0), (100.0, 0.0), (0.0, 290.0), (310.0, 0.0), (5000.0, 5000.0), (-299.0, 0.0)]
        .iter()
        .enumerate()
        .map(|(i, &(x, y))| b.stop_at(&format!("S{i}"), x, y))
        .collect();
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 300.0, 1.5);
    let to = |i: usize| fp.from(s[i]).map(|(t, _, _)| t).collect::<Vec<_>>();
    assert_eq!(
        (fp.off.len(), to(0), to(1), to(4).is_empty()),
        (tt.stops.len() + 1, vec![s[1], s[2], s[5]], vec![s[0], s[3]], true)
    );
    let (v, f) = fp.get(s[0], s[1]).unwrap();
    assert!((v as i32 - 150).abs() <= 2 && f == 0 && fp.get(s[1], s[0]) == Some((v, f)));
    let (mut b, mut rng) = (Builder::new(), Rng(7));
    for i in 0..400 {
        b.stop_at(&format!("R{i}"), rng.below(4000) as f32, rng.below(4000) as f32);
    }
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 250.0, 1.0);
    for i in 0..400u32 {
        let expect: Vec<u32> = (0..400u32)
            .filter(|&j| j != i && tt.stops[i as usize].pos.dist_m(&tt.stops[j as usize].pos) < 250.0)
            .collect();
        assert_eq!(fp.from(i).map(|(t, _, _)| t).collect::<Vec<_>>(), expect);
    }
}

#[test]
fn delay_index_and_very_late_train() {
    let mut b = Builder::new();
    let ([a, x, c, d], line) = (b.stops(["A", "X", "C", "D"]), b.line("loop", Mode::Bus));
    let (lp, back) = (b.pattern(line, &[a, x, c, x, d]), b.pattern(line, &[d, a]));
    let (ts, bs) =
        (b.every(lp, hm(8, 0), 3600, 3, &[0, 300, 600, 900, 1200]), b.every(back, hm(8, 0), 3600, 3, &[0, 300]));
    let w = World::new(b);
    let (tt, sparse) = (w.tt(), (1..=10).map(|i| QD + i).collect::<Vec<_>>());
    let pat = |id: usize| tt.trips[w.t(id) as usize].pattern;
    let mut live = TestLive::delayed(QD, w.t(ts[0]), 5, 3, 700);
    live.map.get_mut(&(QD, w.t(ts[0]))).unwrap().set_dep_delay(1, -540);
    live.delay(QD, w.t(ts[1]), 5, 0, 60);
    for &date in &sparse {
        live.delay(date, w.t(ts[2]), 5, 0, 30);
    }
    live.index(tt);
    let bd = live.delay_bounds(QD);
    assert_eq!((bd.stop(a), bd.stop(x), bd.stop(c), bd.stop(d)), (Some(60), Some(700), Some(60), Some(700)));
    assert_eq!((bd.early_departure(a), bd.early_departure(x), bd.early_departure(c)), (0, 540, 0));
    assert_eq!((bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))), (Some(700), None));
    assert_eq!(
        sparse.iter().filter(|&&date| !live.delay_bounds(date).pattern.is_empty()).count(),
        DelayIndex::MAX_DATES - 1
    );
    for &date in &sparse {
        let bd = live.delay_bounds(date);
        assert_eq!(
            (bd.max, bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))),
            (30, Some(30), if bd.pattern.is_empty() { Some(30) } else { None })
        );
    }

    let mut b = Builder::new();
    let ([a, x, c], lr, lb) = (b.stops(["A", "X", "C"]), b.line("IC", Mode::Rail), b.line("bus", Mode::Bus));
    let (ic, feeder) = (b.pattern(lr, &[a, x]), b.pattern(lb, &[x, c]));
    let ics = b.every(ic, hm(6, 0), 3600, 16, &[0, 1800]);
    b.every(feeder, hm(6, 10), 1200, 50, &[0, 600]);
    let w = World::new(b);
    let mut live = TestLive::delayed(QD, w.t(ics[0]), 2, 0, 10_478);
    live.index(w.tt());
    let js = w.go_live(hm(8, 30), a, c, &live);
    assert_eq!(rides(&js[0])[0], (w.t(ics[0]), 0, 1));
    assert_eq!(
        js[0].legs.iter().find_map(|l| if let Leg::Ride { dep, .. } = l { Some(*dep) } else { None }),
        Some(hm(6, 0) + 10_478)
    );
    assert_eq!(w.go_live(hm(8, 30), a, c, &GlobalOnly(&live)), js);
    let plain = w.q(hm(8, 30), a, c).date(QD + 7).run();
    assert_eq!(
        (w.q(hm(8, 30), a, c).date(QD + 7).live(&live).run(), rides(&plain[0])[0]),
        (plain, (w.t(ics[3]), 0, 1))
    );
}

// --- randomized & brute-force property tests ---

fn gen_world(seed: u64, large: bool, conts: bool) -> (World, Vec<Footpaths>) {
    let mut rng =
        Rng(if large { seed.wrapping_mul(6364136223846793005).wrapping_add(11) } else { seed * 2654435761 + 1 });
    let (mut decl, mut b) = (Vec::new(), Builder::new());
    let n_stops = if large { rng.range(15, 70) } else { rng.range(8, 14) } as usize;
    let span_xy = if large { 6000 } else { 3000 };
    let stops: Vec<_> = (0..n_stops)
        .map(|i| b.stop_at(&format!("S{i}"), rng.below(span_xy) as f32, rng.below(span_xy) as f32))
        .collect();
    let lines = [b.line("bus", Mode::Bus), b.line("rail", Mode::Rail), b.line("tram", Mode::Tram)];
    let alt = [b.service(&[0, 1, 2, 4, 5, 6, 7]), b.service(&[3, 4, 5]), b.service(&[2, 3])];
    for _ in 0..if large { rng.range(10, 40) } else { rng.range(6, 14) } {
        let len = if large { rng.range(2, 10) } else { rng.range(2, 6) } as usize;
        let mut seq = Vec::new();
        while seq.len() < len {
            let s = stops[rng.below(n_stops as u64) as usize];
            if !seq.contains(&s) {
                seq.push(s);
            }
        }
        let flags: Vec<u8> = (0..len)
            .map(|_| match rng.below(if large { 14 } else { 12 }) {
                0 => FLAG_NO_PICKUP,
                1 => FLAG_NO_DROPOFF,
                _ => 0,
            })
            .collect();
        let line = lines[rng.below(3) as usize];
        let p = b.pat(line, &seq, &flags);
        let mut offs = vec![(0, if large { rng.range(0, 1) * 60 } else { 0 })];
        for i in 1..len {
            let arr = offs[i - 1].1 + if large { rng.range(1, 25) } else { rng.range(2, 12) } * 60;
            offs.push((arr, arr + rng.range(0, if large { 3 } else { 2 }) * 30));
        }
        let (mut t, hw, fast) = (
            rng.range(if large { 180 } else { 240 }, 540) * 60,
            rng.range(if large { 5 } else { 4 }, if large { 70 } else { 50 }) * 60,
            large && rng.below(3) == 0,
        );
        let until =
            if rng.below(4) == 0 { rng.range(28, 34) } else { rng.range(if large { 18 } else { 20 }, 27) } * 3600;
        while t < until {
            let service = if rng.below(4) == 0 { alt[rng.below(3) as usize] } else { 0 };
            let f = if fast && rng.below(3) == 0 { 0.7 } else { 1.0 };
            let times: Vec<_> =
                offs.iter().map(|&(a, d)| (t + (a as f32 * f) as Secs, t + (d as f32 * f) as Secs)).collect();
            decl.push((b.trip_on(p, service, &times), seq.clone(), times, line));
            t += hw;
        }
    }
    if conts {
        for _ in 0..if large { decl.len() / 4 } else { rng.range(4, 12) as usize } {
            let a = rng.below(decl.len() as u64) as usize;
            let arr = decl[a].2.last().unwrap().0;
            let cands: Vec<_> = (0..decl.len())
                .filter(|&j| {
                    j != a && (large || decl[j].3 == decl[a].3) && (0..=3 * 3600).contains(&(decl[j].2[0].1 - arr))
                })
                .collect();
            if cands.is_empty() {
                continue;
            }
            let same: Vec<_> = if large {
                cands.iter().copied().filter(|&j| decl[j].1[0] == *decl[a].1.last().unwrap()).collect()
            } else {
                Vec::new()
            };
            let pool = if !same.is_empty() && rng.below(3) > 0 { &same } else { &cands };
            let pick = pool[rng.below(pool.len() as u64) as usize];
            b.cont(decl[a].0, decl[pick].0, if large && rng.below(5) == 0 { alt[rng.below(3) as usize] } else { NONE });
        }
    }
    let w = World::new(b);
    let n = w.tt().stops.len();
    let mut fps = vec![crowfly_footpaths(w.tt(), if large { rng.range(300, 1500) as f32 } else { 500.0 }, 1.3)];
    if large {
        let mut list = Vec::new();
        for _ in 0..n * 2 {
            let (x, y) = (rng.below(n as u64) as StopIdx, rng.below(n as u64) as StopIdx);
            if x != y && !list.iter().any(|&(a, b, _, _)| a == x && b == y) {
                list.push((x, y, rng.range(0, 900) as u16, rng.range(0, 120) as u16));
            }
        }
        fps.extend([footpaths(n, &list), footpaths(n, &[])]);
    }
    (w, fps)
}

fn via_walks(q: &Query) -> (Secs, Secs) {
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let w = |x: Option<Secs>| x.filter(|&x| x >= 0).unwrap_or(INF);
    (vias.first().map_or(INF, |v| w(v.from_origin)), vias.last().map_or(INF, |v| w(v.to_dest)))
}

fn oracle(tt: &Timetable, q: &Query, tau: Secs, seed_until: Secs) -> Vec<(usize, Secs)> {
    let (n, k_max) = (tt.stops.len(), (q.max_transfers as usize + 1).min(MAX_RIDES));
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let nl = vias.len() + 1;
    let of = |l: usize, s: StopIdx| vias.get(l).is_some_and(|v| v.stops.contains(&s));
    let mut acc = vec![INF; n];
    for &(s, a) in q.access {
        acc[s as usize] = acc[s as usize].min(a);
    }
    let (mut ready, mut ride, mut place) = (
        vec![vec![vec![INF; n]; nl]; k_max + 1],
        vec![vec![vec![INF; n]; nl]; k_max + 1],
        vec![vec![[INF; 2]; nl]; k_max + 1],
    );
    let pick = |v: [Secs; 2], own: bool| if own { v[0] } else { v[0].min(v[1]) };
    let (w0, to_dest) = via_walks(q);
    let mut vseed = vec![vec![INF; n]; nl];
    let propagate = |dst: &mut [Vec<Secs>], mut l: usize, s: StopIdx, mut t: Secs| loop {
        dst[l][s as usize] = dst[l][s as usize].min(t);
        if !of(l, s) {
            break;
        }
        t += vias[l].stay;
        l += 1;
    };
    if nl > 1 && w0 != INF {
        for &(t, w) in vias[0].leave {
            propagate(&mut vseed, 1, t, tau + w0 + vias[0].stay + w);
        }
    }
    for (s, &a) in acc.iter().enumerate() {
        if a != INF {
            propagate(&mut ready[0], 0, s as StopIdx, tau + a);
        }
    }
    let days = [-1, 0, 1].map(|d| (q.date + d, day_shift(q, q.date + d)));
    let (mut front, mut best) = (Vec::new(), INF);
    for k in 1..=k_max {
        for (date, shift) in days {
            for t in 0..tt.trips.len() as TripIdx {
                if !tt.trip_active(t, date) || q.modes & tt.trip_line(t).mode.bit() == 0 {
                    continue;
                }
                let p = tt.trips[t as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                for i in 0..stops.len() - 1 {
                    let (s, (_, dep, skip)) = (stops[i] as usize, live_times(tt, q, t, date, shift, i));
                    if flags[i] & FLAG_NO_PICKUP != 0 || skip {
                        continue;
                    }
                    for l in 0..nl {
                        let r0 = ready[0][l][s];
                        let seeded = |r: Secs| r != INF && dep >= r && dep <= seed_until.saturating_add(r - tau);
                        let ok = if k == 1 {
                            (seeded(r0) || seeded(vseed[l][s])) && !(of(l, s as StopIdx) && vias[l].stay == 0)
                        } else {
                            let r = ready[k - 1][l][s];
                            r != INF && (0..k - 1).all(|j| ready[j][l][s] > r) && dep >= r && dep < r0
                        };
                        if !ok {
                            continue;
                        }
                        let mut lay = l;
                        for j in i + 1..stops.len() {
                            let (sj, (arr, dep, skip)) = (stops[j], live_times(tt, q, t, date, shift, j));
                            if flags[j] & FLAG_NO_DROPOFF == 0 && !skip {
                                propagate(&mut ride[k], lay, sj, arr);
                            }
                            if k >= 2
                                && lay == 0
                                && j + 1 < stops.len()
                                && flags[j] & FLAG_NO_PICKUP == 0
                                && !skip
                                && dep >= ready[0][0][sj as usize]
                            {
                                break;
                            }
                            while !skip && of(lay, sj) && vias[lay].stay == 0 {
                                lay += 1;
                            }
                        }
                    }
                }
            }
        }
        for l in 0..nl {
            for s in 0..n {
                let a = ride[k][l][s];
                if a == INF {
                    continue;
                }
                ready[k][l][s] = ready[k][l][s].min(a + q.transfer_margin);
                for (to, v, f) in q.footpaths.from(s as StopIdx) {
                    let w = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
                    if w <= q.max_walk && to as usize != s {
                        propagate(&mut ready[k], l, to, a + w + q.transfer_margin);
                    }
                }
            }
        }
        for l in 0..nl - 1 {
            let v = &vias[l];
            for &(s, w) in v.arrive {
                let a = ride[k][l][s as usize];
                if a != INF {
                    let p = &mut place[k][l + 1][of(l, s) as usize];
                    *p = (*p).min(a + w);
                }
            }
            for &(t, w) in v.leave {
                let b = pick(place[k][l + 1], of(l, t));
                if b != INF {
                    propagate(&mut ready[k], l + 1, t, b + v.stay + w + q.transfer_margin);
                }
            }
        }
        let last = &ride[k][nl - 1];
        let mut arr = q
            .egress
            .iter()
            .filter(|e| last[e.0 as usize] != INF)
            .map(|e| last[e.0 as usize] + e.1)
            .min()
            .unwrap_or(INF);
        if nl > 1 {
            let p = place[k][nl - 1][0].min(place[k][nl - 1][1]);
            if p != INF && to_dest != INF {
                arr = arr.min(p + vias[nl - 2].stay + to_dest);
            }
        }
        if arr < best {
            best = arr;
            front.push((k, arr));
        }
    }
    front
}

fn oracle_range(tt: &Timetable, q: &Query) -> Vec<(Secs, usize, Secs)> {
    let mut taus = Vec::new();
    let days = [-1, 0, 1].map(|d| (q.date + d, day_shift(q, q.date + d)));
    let mut starts: Vec<(StopIdx, Secs)> = q.access.to_vec();
    if let Some(v) = q.via.first() {
        let w0 = via_walks(q).0;
        if w0 != INF {
            starts.extend(v.leave.iter().map(|&(t, w)| (t, w0 + v.stay + w)));
        }
    }
    for (i, &(s, a)) in starts.iter().enumerate() {
        let mut ways = vec![a];
        for v in q.via.iter().take(MAX_VIA).skip((i >= q.access.len()) as usize).take_while(|v| v.stops.contains(&s)) {
            ways.push(ways[ways.len() - 1] + v.stay);
        }
        for &(p, pos) in tt.stop_patterns(s) {
            let pat = &tt.patterns[p as usize];
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                for (date, shift) in days {
                    if tt.trip_active(t, date) {
                        let dep = live_times(tt, q, t, date, shift, pos as usize).1;
                        for &a in &ways {
                            if dep - a >= q.from && dep - a <= q.from + q.window {
                                taus.push(dep - a);
                            }
                        }
                    }
                }
            }
        }
    }
    taus.sort();
    taus.dedup();
    let all: Vec<_> = taus
        .iter()
        .flat_map(|&tau| oracle(tt, q, tau, q.from + q.window).into_iter().map(move |(k, arr)| (tau, k, arr)))
        .collect();
    let mut out = sorted(
        all.iter()
            .filter(|a| !all.iter().any(|b| b != *a && b.0 >= a.0 && b.1 <= a.1 && b.2 <= a.2))
            .copied()
            .collect(),
    );
    out.dedup();
    out
}

#[derive(Clone)]
struct Case {
    acc: Vec<(StopIdx, Secs)>,
    egr: Vec<(StopIdx, Secs)>,
    date: Date,
    from: Secs,
    window: Secs,
    max_transfers: u8,
    margin: Secs,
    speed: f32,
    max_walk: Secs,
    modes: u16,
}
impl Case {
    fn q<'a>(&'a self, fp: &'a Footpaths) -> Query<'a> {
        let mut q = Query::new(self.date, self.from, &self.acc, &self.egr, fp);
        (q.window, q.max_transfers, q.transfer_margin, q.walk_speed, q.max_walk, q.modes) =
            (self.window, self.max_transfers, self.margin, self.speed, self.max_walk, self.modes);
        q
    }
}

fn random_case(rng: &mut Rng, n_stops: usize) -> Case {
    let acc: Vec<_> =
        (0..rng.range(1, 3)).map(|_| (rng.below(n_stops as u64) as StopIdx, rng.range(0, 8) * 45)).collect();
    let (mut egr, n_egr) = (Vec::new(), rng.range(1, 3) as usize);
    while egr.len() < n_egr {
        let s = rng.below(n_stops as u64) as StopIdx;
        if acc.iter().all(|a| a.0 != s) {
            egr.push((s, rng.range(0, 8) * 45));
        }
    }
    let from = match rng.below(4) {
        0 => rng.range(0, 3 * 3600),
        1 => rng.range(22 * 3600, 25 * 3600),
        _ => rng.range(5 * 3600, 21 * 3600),
    };
    Case {
        acc,
        egr,
        from,
        window: 0,
        max_transfers: rng.range(0, 4) as u8,
        margin: rng.range(0, 4) * 60,
        date: if rng.below(5) == 0 {
            D0 + [-1, 0, N_DAYS as i32 - 1, N_DAYS as i32][rng.below(4) as usize]
        } else {
            D0 + rng.range(2, 6)
        },
        speed: [0.8, 1.3, 1.8][rng.below(3) as usize],
        max_walk: [200, 600, 900][rng.below(3) as usize],
        modes: if rng.below(5) == 0 { Mode::Bus.bit() | Mode::Rail.bit() } else { ALL_MODES },
    }
}

fn gen_live(rng: &mut Rng, tt: &Timetable, dates: &[Date], with_outliers: bool) -> TestLive {
    let mut live = TestLive::default();
    let roll = if with_outliers { 14 } else { 10 };
    for t in 0..tt.trips.len() as TripIdx {
        let n = n_stops(tt, t);
        for &date in dates {
            match rng.below(roll) {
                0 => {
                    live.delay(
                        date,
                        t,
                        n,
                        rng.below(n as u64) as usize,
                        rng.range(1, if with_outliers { 14 } else { 30 }) * 60,
                    );
                }
                1 => {
                    live.delay(
                        date,
                        t,
                        n,
                        0,
                        if with_outliers { -rng.range(1, EARLY_SLACK / 30) * 30 } else { rng.range(-2, 5) * 30 },
                    );
                }
                2 => {
                    live.cancel(date, t);
                }
                3 => {
                    live.skip(date, t, n, rng.below(n as u64) as usize);
                }
                4 | 5 if with_outliers => {
                    let l = live.map.entry((date, t)).or_insert_with(|| TripLive::with_stops(n));
                    l.resize_stops(n);
                    let mut d = rng.range(-EARLY_SLACK / 60, 10) * 60;
                    for i in 0..n {
                        l.set_arr_delay(i, d);
                        l.set_dep_delay(i, d + rng.range(0, 1) * 60);
                        d = (d + rng.range(-2, 4) * 60).max(-EARLY_SLACK);
                    }
                    l.observed_pos = -1;
                    if rng.below(3) == 0 {
                        for i in 0..n {
                            if rng.below(4) == 0 {
                                l.set_skipped(i, true);
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    }
    if with_outliers {
        for _ in 0..rng.range(1, 3) {
            let t = rng.below(tt.trips.len() as u64) as TripIdx;
            let n = n_stops(tt, t);
            live.delay(
                dates[rng.below(dates.len() as u64) as usize],
                t,
                n,
                rng.below(n as u64) as usize,
                10_478 - rng.range(0, 60) * 60,
            );
        }
        live.index(tt);
    }
    live
}

/// Counts the trips it is asked for.
struct Counted<'a>(&'a TestLive, std::sync::atomic::AtomicUsize);
impl LiveView for Counted<'_> {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> {
        self.1.fetch_add(1, Ordering::Relaxed);
        self.0.trip(date, trip)
    }
    fn max_delay(&self) -> Secs {
        self.0.max_delay()
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        self.0.delay_bounds(date)
    }
}

/// Every trip of the three service days, whatever its quarter hours or its pattern's bound.
fn all_vehicles(tt: &Timetable, bbox: &BBox, date: Date, now: Secs, live: Option<&dyn LiveView>) -> Vec<VehicleSeg> {
    let mut out = Vec::new();
    for day in date - 1..=date + 1 {
        let shift = (time::service_day_start_unix(day) - time::service_day_start_unix(date)) as Secs;
        for trip in (0..tt.trips.len() as TripIdx).filter(|&t| tt.trip_active(t, day)) {
            let (l, n) = (live.and_then(|l| l.trip(day, trip)), n_stops(tt, trip));
            if l.is_some_and(|l| l.cancelled) {
                continue;
            }
            let arr = |i: usize| tt.arr(trip, i) + shift + l.map_or(0, |l| l.arr_delay_at(i));
            let dep = |i: usize| tt.dep(trip, i) + shift + l.map_or(0, |l| l.dep_delay_at(i));
            let stops = tt.pattern_stops(tt.trips[trip as usize].pattern);
            let pos = |i: usize| {
                let q = l.map_or(NONE, |l| l.quay_at(i));
                &tt.stops[if q != NONE { q } else { stops[i] } as usize].pos
            };
            if !l.is_some_and(|l| l.has_skipped()) {
                let Some(i) = (0..n).find(|&i| now < dep(i)).or((now < arr(n - 1) + END_SLACK).then_some(n - 1)) else {
                    continue;
                };
                if i + 1 < n && now >= arr(i) {
                    if bbox.contains(pos(i)) {
                        out.push(VehicleSeg {
                            trip,
                            date: day,
                            pos: i as u16,
                            dwell: true,
                            dep: dep(i),
                            arr: arr(i + 1),
                        });
                    }
                } else if i > 0 && segment_hits(pos(i - 1), pos(i), bbox) {
                    out.push(VehicleSeg {
                        trip,
                        date: day,
                        pos: i as u16 - 1,
                        dwell: false,
                        dep: dep(i - 1),
                        arr: arr(i),
                    });
                }
                continue;
            }
            let l = l.unwrap();
            let served: Vec<_> = (0..n)
                .filter(|&i| !l.is_stop_skipped(i))
                .map(|i| {
                    let a = if i > 0 { arr(i) } else { dep(i) };
                    let d = if i + 1 < n { dep(i).max(a) } else { a };
                    (i, a, d)
                })
                .collect();
            if served.len() < 2 {
                continue;
            }
            let Some(k) = served
                .iter()
                .position(|&(_, _, d)| now < d)
                .or_else(|| (now < served.last().unwrap().1 + END_SLACK).then_some(served.len() - 1))
            else {
                continue;
            };
            let (i, a_i, d_i) = served[k];
            if k + 1 < served.len() && now >= a_i {
                if bbox.contains(pos(i)) {
                    out.push(VehicleSeg {
                        trip,
                        date: day,
                        pos: i as u16,
                        dwell: true,
                        dep: d_i,
                        arr: served[k + 1].1,
                    });
                }
            } else if k > 0
                && (k + 1 < served.len() || now < a_i + END_SLACK)
                && segment_hits(pos(served[k - 1].0), pos(i), bbox)
            {
                out.push(VehicleSeg {
                    trip,
                    date: day,
                    pos: served[k - 1].0 as u16,
                    dwell: false,
                    dep: served[k - 1].2,
                    arr: a_i,
                });
            }
        }
    }
    out
}

#[test]
fn vehicles_match_a_scan_of_every_trip() {
    let (mut found, mut late) = (0, 0);
    for seed in 1..=60 {
        let ((w, _), mut rng) = (gen_world(seed, false, false), Rng(seed * 131 + 7));
        let live = gen_live(&mut rng, w.tt(), &[QD - 1, QD, QD + 1], true);
        let (all, part) =
            (BBox::around(LatLon::from_xy(1500.0, 1500.0), 5000.0), BBox::around(LatLon::from_xy(800.0, 800.0), 700.0));
        // moments a very late trip is about to arrive, and any others
        let arrives = |t: TripIdx| {
            live.trip(QD, t)
                .map(|l| (l.arr_delay_at(l.len().max(1) - 1), l.len()))
                .filter(|x| x.0 > 3600)
                .map(|(d, n)| w.tt().arr(t, n - 1) + d - 1)
        };
        let late_at: Vec<_> = (0..w.tt().trips.len() as TripIdx).filter_map(arrives).collect();
        for now in late_at.into_iter().chain((0..20).map(|_| rng.range(0, 30 * 3600))) {
            for bbox in [&all, &part] {
                for l in [None, Some(&live as &dyn LiveView), Some(&GlobalOnly(&live))] {
                    let want = all_vehicles(w.tt(), bbox, QD, now, l);
                    let got = w.rt.vehicles(bbox, QD, now, l);
                    let off: Vec<_> = want
                        .iter()
                        .filter(|v| !got.contains(v))
                        .chain(got.iter().filter(|v| !want.contains(v)))
                        .collect();
                    assert!(got == want, "seed {seed} at {now}, live {}: {off:?}", l.is_some());
                    found += want.len();
                    late += want
                        .iter()
                        .filter(|v| {
                            l.is_some_and(|l| {
                                l.trip(v.date, v.trip).is_some_and(|t| t.arr_delay_at(v.pos as usize + 1) > 3600)
                            })
                        })
                        .count();
                }
            }
        }
    }
    assert!(found > 10_000 && late > 60, "{found} vehicles, {late} of them over an hour late");
}

#[test]
fn vehicles_follow_skipped_stops_and_moved_platforms() {
    let mut b = Builder::new();
    let a = b.stop_at("A", 0.0, 0.0);
    let mid = b.stop_at("B", 5000.0, 0.0);
    let c = b.stop_at("C", 10_000.0, 0.0);
    // Second platform at station A, 350 m west of planned quay (outside planned A->C pattern bbox).
    let a_alt = b.tt.stops.len() as StopIdx;
    b.tt.stations[a as usize].stops.push(a_alt);
    b.tt.stops.push(Stop {
        gtfs_id: "A_alt".into(),
        sloid: String::new(),
        station: a,
        pos: LatLon::from_xy(-350.0, 0.0),
        label: "44".into(),
        sectors: String::new(),
        precision: Precision::Edge,
        compass: -1,
        access: QuayAccess::Unknown,
        modes: 0,
    });
    // Second platform at station B, 350 m north of planned quay.
    let b_alt = b.tt.stops.len() as StopIdx;
    b.tt.stations[mid as usize].stops.push(b_alt);
    b.tt.stops.push(Stop {
        gtfs_id: "B_alt".into(),
        sloid: String::new(),
        station: mid,
        pos: LatLon::from_xy(5000.0, 350.0),
        label: "44".into(),
        sectors: String::new(),
        precision: Precision::Edge,
        compass: -1,
        access: QuayAccess::Unknown,
        modes: 0,
    });
    let line = b.line("IC", Mode::Rail);
    let pat = b.pattern(line, &[a, mid, c]);
    let t = b.trip_on(pat, 0, &[(hm(10, 0), hm(10, 0)), (hm(10, 5), hm(10, 7)), (hm(10, 15), hm(10, 15))]);
    let w = World::new(b);
    let trip = w.t(t);
    let seg = |pos, dwell, dep, arr| VehicleSeg { trip, date: QD, pos, dwell, dep, arr };

    // 1. Intermediate stop B is skipped: at 10:06 the train runs directly A->C, so a viewport on A->C excluding B must find it.
    let skip_b = TestLive::skipped(QD, trip, 3, 1);
    let corridor = BBox::around(LatLon::from_xy(3500.0, 0.0), 800.0);
    assert_eq!(
        w.rt.vehicles(&corridor, QD, hm(10, 6), Some(&skip_b)),
        vec![seg(0, false, hm(10, 0), hm(10, 15))],
        "train skipping B must appear as A->C inside corridor excluding B"
    );

    // 2. Last stop C is skipped: train ends at B (10:05), so after END_SLACK at 10:06:30 it must not linger on the map.
    let skip_c = TestLive::skipped(QD, trip, 3, 2);
    let all = BBox::around(LatLon::from_xy(5000.0, 0.0), 20_000.0);
    assert!(
        w.rt.vehicles(&all, QD, hm(10, 6) + 30, Some(&skip_c)).is_empty(),
        "train whose final stop C is skipped must not appear past B arrival + END_SLACK"
    );

    // 3. Standing stop B moved to B_alt (350 m away): zoomed viewport around B_alt (excluding planned B) must find it.
    let mut moved_b = TripLive::with_stops(3);
    moved_b.set_quay(1, b_alt);
    let live_b = TestLive::one(QD, trip, moved_b);
    let around_b_alt = BBox::around(LatLon::from_xy(5000.0, 350.0), 100.0);
    assert_eq!(
        w.rt.vehicles(&around_b_alt, QD, hm(10, 6), Some(&live_b)),
        vec![seg(1, true, hm(10, 7), hm(10, 15))],
        "standing train moved to B_alt must appear in tight viewport around B_alt"
    );

    // 4. First stop A moved to A_alt (350 m west, outside planned A->C pattern bbox): tight viewport at A_alt must find it leaving.
    let mut moved_a = TripLive::with_stops(3);
    moved_a.set_quay(0, a_alt);
    let live_a = TestLive::one(QD, trip, moved_a);
    let around_a_alt = BBox::around(LatLon::from_xy(-350.0, 0.0), 100.0);
    assert_eq!(
        w.rt.vehicles(&around_a_alt, QD, hm(10, 1), Some(&live_a)),
        vec![seg(0, false, hm(10, 0), hm(10, 5))],
        "train leaving moved platform A_alt outside planned pattern bbox must appear"
    );
}

#[test]
fn one_late_train_does_not_widen_the_scan_of_the_others() {
    let mut b = Builder::new();
    let l = b.line("1", Mode::Rail);
    let ids: Vec<_> = (0..20)
        .map(|k| {
            let (a, z) = (b.stop_at(&format!("A{k}"), 0.0, k as f32), b.stop_at(&format!("Z{k}"), 10_000.0, k as f32));
            let p = b.pattern(l, &[a, z]);
            b.every(p, hm(6, 0), 600, 72, &[0, 600])
        })
        .collect();
    let (w, all) = (World::new(b), BBox::around(LatLon::from_xy(5000.0, 0.0), 20_000.0));
    let asked = |late: Secs| {
        let mut live = TestLive::delayed(QD, w.t(ids[0][20]), 2, 0, late);
        live.index(w.tt());
        let c = Counted(&live, Default::default());
        let v = w.rt.vehicles(&all, QD, hm(9, 25) + late, Some(&c));
        assert!(v.iter().any(|v| v.trip == w.t(ids[0][20])) && v.len() == 20 + (late > 0) as usize, "{v:?}");
        c.1.into_inner()
    };
    let (on_time, outlier) = (asked(0), asked(10_200));
    assert!(outlier <= on_time + 20 * 4 + 20, "asked for {outlier} trips, {on_time} without a late train");
}

#[test]
fn random_brute_force_live_and_bounds() {
    let (mut found_ea, mut found_rng) = (0, 0);
    for seed in 1..=60 {
        let ((w, fps), mut rng) = (gen_world(seed, false, false), Rng(seed * 977 + 5));
        for _ in 0..25 {
            let case = random_case(&mut rng, w.tt().stops.len());
            let q = case.q(&fps[0]);
            let js = w.plan(&q);
            assert_eq!(
                sorted(js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect()),
                oracle(w.tt(), &q, q.from, INF - 100_000),
                "seed {seed}"
            );
            found_ea += js.len();
        }
    }
    for seed in 1..=40 {
        let ((w, fps), mut rng) = (gen_world(seed + 100, false, false), Rng(seed * 31 + 3));
        for _ in 0..12 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            case.window = rng.range(1, 16) * 900;
            let q = case.q(&fps[0]);
            let js = w.plan(&q);
            assert_eq!(
                sorted(js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect()),
                oracle_range(w.tt(), &q),
                "seed {seed}"
            );
            found_rng += js.len();
        }
    }
    assert!(found_ea > 1000 && found_rng > 2000, "ea={found_ea} rng={found_rng}");

    let (mut cut, dates) = (0, (D0 + 1..D0 + 8).collect::<Vec<_>>());
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 500, false, false);
        let (tt, mut rng) = (w.tt(), Rng(seed * 131 + 9));
        let live = gen_live(&mut rng, tt, &dates, false);
        for _ in 0..15 {
            let case = random_case(&mut rng, tt.stops.len());
            let mut q = case.q(&fps[0]);
            q.live = Some(&live);
            let (js, want) = (w.plan(&q), oracle(tt, &q, q.from, INF - 100_000));
            let got = sorted(js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect());
            assert_eq!(got, want, "live search, seed {seed} at {}", q.from);
            q.window = 3600;
            w.plan(&q);
        }
    }
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 900, false, false);
        let (tt, mut rng) = (w.tt(), Rng(seed * 53 + 7));
        let live = if seed % 2 == 0 { gen_live(&mut rng, tt, &dates, false) } else { TestLive::default() };
        for _ in 0..15 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 1800, 3 * 3600, 6 * 3600][rng.below(4) as usize];
            let mut q = case.q(&fps[0]);
            if seed % 2 == 0 {
                q.live = Some(&live);
            }
            let all = w.plan(&q);
            let mut bounds: Vec<Secs> = all.iter().flat_map(|j| [j.arr, j.arr - 1]).collect();
            bounds.push(q.from + rng.range(0, 4 * 3600));
            for _ in 0..3 {
                let m = bounds[rng.below(bounds.len() as u64) as usize];
                let want: Vec<_> = all.iter().filter(|j| j.arr <= m).cloned().collect();
                q.max_arr = Some(m);
                assert_eq!(plan_key(&q, &w.plan(&q)), plan_key(&q, &want), "seed {seed} bound {m}");
                cut += (want.len() < all.len()) as usize;
            }
        }
    }
    assert!(cut > 300, "cut={cut}");
}

#[test]
fn scratch_is_clean_between_queries_and_threads() {
    let ((w, fps), mut rng) = (gen_world(4242, false, false), Rng(99));
    let n = w.tt().stops.len();
    let cases: Vec<_> = (0..40)
        .map(|_| {
            let mut c = random_case(&mut rng, n);
            c.window = if rng.below(2) == 0 { 0 } else { 5400 };
            c
        })
        .collect();
    let run = |c: &Case| w.rt.plan(&c.q(&fps[0]));
    let reference: Vec<_> = cases.iter().map(|c| std::thread::scope(|s| s.spawn(|| run(c)).join().unwrap())).collect();
    for i in (0..cases.len()).rev().chain(0..cases.len()) {
        assert_eq!(run(&cases[i]), reference[i]);
    }
    std::thread::scope(|s| {
        for t in 0..8 {
            let (cases, reference, run) = (&cases, &reference, &run);
            s.spawn(move || {
                for r in 0..5 {
                    for i in 0..cases.len() {
                        assert_eq!(
                            run(&cases[(i * 7 + t + r) % cases.len()]),
                            reference[(i * 7 + t + r) % cases.len()]
                        );
                    }
                }
            });
        }
    });
    let (w2, fps2) = gen_world(4243, false, false);
    w2.plan(&Query::new(QD, hm(8, 0), &[(0, 0)], &[(3, 0)], &fps2[0]));
    assert_eq!(run(&cases[0]), reference[0]);
}

#[test]
fn live_bounds_match_global_lookback() {
    let (mut journeys, mut live_rides) = (0, 0);
    for seed in 1..=200 {
        let (w, fps) = gen_world(seed + 900, false, true);
        let (tt, mut rng) = (w.tt(), Rng(seed * 7919 + 1));
        let first = D0 + rng.range(1, 5);
        let dates: Vec<Date> = (first..first + rng.range(1, 3)).collect();
        let live = gen_live(&mut rng, tt, &dates, true);
        let global = GlobalOnly(&live);
        assert!(live.max_delay() > 6000);
        for _ in 0..30 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 0, 1800, 7200][rng.below(4) as usize];
            let mut q = case.q(&fps[0]);
            if rng.below(6) == 0 {
                let t = rng.below(tt.trips.len() as u64) as TripIdx;
                let date = q.date + rng.range(-1, 1);
                if tt.trip_active(t, date) {
                    q.onboard = Some(Onboard { trip: t, date, next_pos: rng.below(n_stops(tt, t) as u64) as u16 });
                }
            }
            q.live = Some(&live);
            let got = w.rt.plan(&q);
            q.live = Some(&global);
            assert_eq!(plan_key(&q, &got), plan_key(&q, &w.rt.plan(&q)), "seed {seed}");
            journeys += got.len();
            live_rides += got
                .iter()
                .flat_map(|j| &j.legs)
                .filter(|l| matches!(l, Leg::Ride { trip, date, .. } if live.map.contains_key(&(*date, *trip))))
                .count();
            let stops: Vec<_> = (0..rng.range(1, 3)).map(|_| rng.below(tt.stops.len() as u64) as StopIdx).collect();
            let limit = rng.range(1, 12) as usize;
            assert_eq!(
                w.rt.departures(&stops, q.date, q.from, limit, Some(&live)),
                w.rt.departures(&stops, q.date, q.from, limit, Some(&global)),
                "seed {seed}"
            );
        }
    }
    assert!(journeys > 1500 && live_rides > 300, "journeys={journeys} live_rides={live_rides}");
}

// --- lower-bounds differential & edge-case tests ---

fn bounds_overlay(tt: &Timetable, rng: &mut Rng, date: Date) -> TestLive {
    let mut live = TestLive::default();
    for t in 0..tt.trips.len() as TripIdx {
        let n = n_stops(tt, t);
        for d in date - 1..=date + 1 {
            let r = rng.below(12);
            if r >= 6 {
                continue;
            }
            let mut l = TripLive::with_stops(n);
            match r {
                0 => l.cancelled = true,
                1 => {
                    l.set_skipped(rng.below(n as u64) as usize, true);
                }
                _ => {
                    let (mut x, mut last) = (rng.range(-5, 25) * 60, Secs::MIN);
                    for i in 0..n {
                        let a = (tt.arr(t, i) + x).max(last) - tt.arr(t, i);
                        let dep = (a + rng.range(-1, 3) * 60).max(a.min(0));
                        l.set_arr_delay(i, a);
                        l.set_dep_delay(i, dep);
                        last = (tt.arr(t, i) + a).max(tt.dep(t, i) + dep);
                        x = a + rng.range(-8, 6) * 60;
                    }
                    if n > 2 && rng.below(3) == 0 {
                        let i = rng.range(1, n as i32 - 2) as usize;
                        l.set_skipped(i, true);
                        let junk = [0, l.arr_delay_at(i), rng.range(-30, 60) * 60][rng.below(3) as usize];
                        l.set_arr_delay(i, junk);
                        l.set_dep_delay(i, junk);
                    }
                }
            }
            live.map.insert((d, t), l);
        }
    }
    let live_at = |live: &TestLive, d: Date, t: TripIdx, i: usize| {
        let l = live.map.get(&(d, t));
        (tt.arr(t, i) + l.map_or(0, |l| l.arr_delay_at(i)), tt.dep(t, i) + l.map_or(0, |l| l.dep_delay_at(i)))
    };
    for _ in 0..20 {
        let mut changed = false;
        for c in tt.continuations.clone() {
            let (na, nb) = (n_stops(tt, c.from), n_stops(tt, c.to));
            for d in date - 4..=date + 4 {
                for dd in [-1, 0, 1] {
                    if !(0..=3 * 3600).contains(&(tt.dep(c.to, 0) + dd * DAY - tt.arr(c.from, na - 1))) {
                        continue;
                    }
                    let (a0, d0) = live_at(&live, d + dd, c.to, 0);
                    let deficit = live_at(&live, d, c.from, na - 1).0 - (a0.max(d0) + dd * DAY);
                    if deficit > 0 {
                        let l = live.map.entry((d + dd, c.to)).or_insert_with(|| TripLive::with_stops(nb));
                        l.resize_stops(nb);
                        for i in 0..nb {
                            l.set_arr_delay(i, l.arr_delay_at(i) + deficit);
                            l.set_dep_delay(i, l.dep_delay_at(i) + deficit);
                        }
                        changed = true;
                    }
                }
            }
        }
        if !changed {
            return live;
        }
    }
    TestLive::default()
}

fn check_bounds_same(rt: &Router, q: &Query, what: &str) -> usize {
    rt.set_target_bounds(false);
    let off = rt.plan(q);
    rt.set_target_bounds(true);
    let rides = rt.ride_bounds(q.footpaths, q.egress, q.via);
    let on = rt.plan(&Query { rides: Some(&*rides), ..*q });
    assert_eq!(plan_key(q, &rt.plan(q)), plan_key(q, &on), "{what}: ride bounds change the result");
    assert_eq!(plan_key(q, &on), plan_key(q, &off), "{what}: bounds change the result\n{on:#?}\n{off:#?}");
    on.len()
}

#[test]
fn bounds_do_not_change_results() {
    let (before, mut journeys) = (lower_bounds::PRUNED.load(Ordering::Relaxed), 0);
    for seed in 1..=200 {
        let (w, fps) = gen_world(seed, true, true);
        let (tt, mut rng) = (w.tt().clone(), Rng(seed * 7919 + 1));
        let date = D0 + rng.range(2, 6);
        let mut live = bounds_overlay(&tt, &mut rng, date);
        if rng.below(2) == 0 {
            live.index(&tt);
        }
        for i in 0..30 {
            let mut case = random_case(&mut rng, tt.stops.len());
            (case.date, case.window, case.max_transfers, case.margin, case.max_walk) = (
                date,
                [0, 0, 1800, 3600, 7200][rng.below(5) as usize],
                rng.range(0, 6) as u8,
                rng.range(-3, 3).max(0) * 60,
                [200, 600, 900, 3000][rng.below(4) as usize],
            );
            let walks = |rng: &mut Rng| {
                let mut v: Vec<(StopIdx, Secs)> = (0..rng.range(2, 10))
                    .map(|_| (rng.below(tt.stops.len() as u64) as StopIdx, rng.range(0, 40) * 60))
                    .collect();
                v.sort_by_key(|&(s, w)| (s, -w));
                v.dedup_by_key(|x| x.0);
                v
            };
            let vias: Vec<_> = (0..rng.range(1, MAX_VIA as i32))
                .map(|_| {
                    let stops: Vec<StopIdx> =
                        (0..rng.range(0, 2)).map(|_| rng.below(tt.stops.len() as u64) as StopIdx).collect();
                    let place = stops.is_empty() || rng.below(2) == 0;
                    (
                        stops,
                        rng.range(0, 2) * 600,
                        if place { (walks(&mut rng), walks(&mut rng)) } else { Default::default() },
                    )
                })
                .collect();
            let (from_origin, to_dest) = (
                (rng.below(2) == 0).then(|| rng.range(0, 40) * 60),
                (rng.below(2) == 0).then(|| rng.range(0, 40) * 60),
            );
            let via: Vec<Via> = vias
                .iter()
                .map(|(stops, stay, (arrive, leave))| Via { stops, stay: *stay, arrive, leave, from_origin, to_dest })
                .collect();
            let mut q = case.q(&fps[rng.below(fps.len() as u64) as usize]);
            if rng.below(4) == 0 {
                q.max_arr = Some(q.from + rng.range(10, 240) * 60);
            }
            if rng.below(2) == 0 {
                q.live = Some(&live);
            }
            if rng.below(2) == 0 {
                q.via = &via;
            }
            if rng.below(5) == 0 {
                let trip = rng.below(tt.trips.len() as u64) as TripIdx;
                let ob = Onboard {
                    trip,
                    date: date + rng.range(-1, 1),
                    next_pos: rng.range(1, n_stops(&tt, trip) as i32 - 1) as u16,
                };
                (q.onboard, q.from) = (Some(ob), tt.arr(trip, 0) + (ob.date - date) * DAY + rng.range(0, 30) * 60);
            }
            journeys += check_bounds_same(&w.rt, &q, &format!("seed {seed} query {i}"));
            if q.window > 0 && q.onboard.is_none() {
                let all = w.rt.plan(&q);
                let mut known: Vec<(Secs, Secs, u8)> = all
                    .iter()
                    .step_by(rng.range(1, 3) as usize)
                    .map(|j| {
                        (
                            j.dep + rng.range(-10, 10) * 60,
                            [j.arr, j.arr + 60, Secs::MIN / 2][rng.below(3) as usize],
                            j.transfers,
                        )
                    })
                    .collect();
                known.sort_unstable_by(|a, b| b.cmp(a));
                let better: Vec<_> = all
                    .into_iter()
                    .filter(|j| !known.iter().any(|k| k.0 >= j.dep && k.1 <= j.arr && k.2 <= j.transfers))
                    .collect();
                let rides = w.rt.ride_bounds(q.footpaths, q.egress, q.via);
                assert_eq!(
                    plan_key(&q, &w.rt.plan(&Query { known: &known, rides: Some(&*rides), ..q })),
                    plan_key(&q, &better),
                    "seed {seed} query {i}: known {known:?}"
                );
            }
        }
    }
    let pruned = lower_bounds::PRUNED.load(Ordering::Relaxed) - before;
    assert!(journeys > 3000 && pruned > 10_000, "journeys={journeys} pruned={pruned}");
}

/// Pruning in the layer of a place via changes no journey, legs included, once ties do not go by the order things were found in.
#[test]
fn via_place_pruning_keeps_every_journey() {
    use crate::plan::VIA_PRUNES;
    let (mut pruned, mut journeys) = (0, 0);
    crate::plan::ORDERED.set(true);
    for seed in 1..=150 {
        let (w, fps) = gen_world(seed + 900, true, true);
        let (tt, mut rng) = (w.tt().clone(), Rng(seed * 104_729 + 3));
        let date = D0 + rng.range(2, 6);
        let live = bounds_overlay(&tt, &mut rng, date);
        for _ in 0..20 {
            let mut case = random_case(&mut rng, tt.stops.len());
            (case.date, case.window, case.margin) =
                (date, [0, 1800, 3600, 7200][rng.below(4) as usize], rng.range(0, 3) * 60);
            let walks = |rng: &mut Rng| -> Vec<(StopIdx, Secs)> {
                let mut v: Vec<_> = (0..rng.range(1, 6))
                    .map(|_| (rng.below(tt.stops.len() as u64) as StopIdx, rng.range(0, 20) * 60))
                    .collect();
                v.sort_by_key(|&(s, w)| (s, -w));
                v.dedup_by_key(|x| x.0);
                v
            };
            // Mostly places, now and then a station (with a stay, or seated through), sharing stops with the places.
            let vias: Vec<_> = (0..rng.range(1, MAX_VIA as i32 + 1))
                .map(|_| {
                    let (mut arrive, mut leave) = (walks(&mut rng), walks(&mut rng));
                    let stops: Vec<StopIdx> = if rng.below(3) == 0 {
                        (0..rng.range(1, 3)).map(|_| rng.below(tt.stops.len() as u64) as StopIdx).collect()
                    } else {
                        Vec::new()
                    };
                    for w in [&mut arrive, &mut leave] {
                        w.extend(stops.iter().map(|&s| (s, 0)));
                        w.sort_by_key(|&(s, w)| (s, w));
                        w.dedup_by_key(|x| x.0);
                    }
                    (stops, [0, 0, 300, 1800][rng.below(4) as usize], arrive, leave)
                })
                .collect();
            let (from_origin, to_dest) = (
                (rng.below(3) == 0).then(|| rng.range(0, 30) * 60),
                (rng.below(3) == 0).then(|| rng.range(0, 30) * 60),
            );
            let via: Vec<Via> = vias
                .iter()
                .map(|(stops, stay, arrive, leave)| Via { stops, stay: *stay, arrive, leave, from_origin, to_dest })
                .collect();
            let mut q = Query { via: &via, ..case.q(&fps[rng.below(fps.len() as u64) as usize]) };
            if rng.below(2) == 0 {
                q.live = Some(&live);
            }
            if rng.below(6) == 0 {
                let trip = rng.below(tt.trips.len() as u64) as TripIdx;
                let ob = Onboard { trip, date, next_pos: rng.range(1, n_stops(&tt, trip) as i32 - 1) as u16 };
                (q.onboard, q.from) = (Some(ob), tt.arr(trip, 0) + rng.range(0, 30) * 60);
            }
            let rides = w.rt.ride_bounds(q.footpaths, q.egress, q.via);
            let q = Query { rides: (rng.below(2) == 0).then_some(&*rides), ..q };
            VIA_PRUNES.set(None);
            let off = w.rt.plan(&q);
            VIA_PRUNES.set(Some(0));
            let on = w.rt.plan(&q);
            pruned += VIA_PRUNES.get().unwrap();
            assert_eq!(on, off, "seed {seed}");
            journeys += on.len();
        }
    }
    assert!(journeys > 3000 && pruned > 10_000, "journeys={journeys} pruned={pruned}");
}

fn two_ways(
    bus_arr: Secs,
    build: impl FnOnce(&mut Builder, StopIdx, StopIdx) -> Vec<usize>,
) -> (Router, Vec<TripIdx>, StopIdx, StopIdx) {
    let mut b = Builder::new();
    let ([o, w, d], bus) = (b.stops(["O", "W", "D"]), b.line("bus", Mode::Bus));
    b.trip_at(bus, &[o, w], &[hm(7, 30), hm(7, 40)]);
    b.trip_at(bus, &[o, d], &[hm(7, 45), bus_arr]);
    let ids = build(&mut b, w, d);
    let built = b.build();
    (Router::new(Arc::new(built.tt)), ids.iter().map(|&i| built.trips[i]).collect(), o, d)
}

fn check_two_ways(
    rt: &Router,
    o: StopIdx,
    d: StopIdx,
    fp: &Footpaths,
    margin: Secs,
    live: Option<&dyn LiveView>,
    arr: Secs,
) {
    let (acc, egr) = ([(o, 0)], [(d, 0)]);
    let mut q = Query::new(QD, hm(7, 25), &acc, &egr, fp);
    (q.window, q.transfer_margin, q.live) = (1800, margin, live);
    check_bounds_same(rt, &q, "two ways");
    assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == arr));
}

/// Seated past the via as one trip runs on as another in the next station.
#[test]
fn ride_bounds_via_where_a_trip_runs_on() {
    let mut b = Builder::new();
    let ([o, a, y, z, d], l) = (b.stops(["O", "A", "Y", "Z", "D"]), b.line("1", Mode::Rail));
    b.trip_at(l, &[o, a], &[hm(7, 30), hm(7, 50)]);
    let (t1, t2) = (b.trip_at(l, &[a, y], &[hm(8, 0), hm(8, 20)]), b.trip_at(l, &[z, d], &[hm(8, 25), hm(8, 40)]));
    b.cont(t1, t2, NONE);
    let (w, zs) = (World::new(b), [z]);
    let via = [stop_via(&zs, 0)];
    assert_eq!(check_bounds_same(&w.rt, &w.q(hm(7, 20), o, d).via(&via).1, "via Z"), 1);
}

/// The search boards yesterday's trip but can still take today's through service.
#[test]
fn eve_is_told() {
    for late_bus in [true, false] {
        let mut b = Builder::new();
        let ([o, x, v, d], l) = (b.stops(["O", "X", "V", "D"]), b.line("N1", Mode::Bus));
        let (ox, xv, vd) = (b.pattern(l, &[o, x]), b.pattern(l, &[x, v]), b.pattern(l, &[v, d]));
        if late_bus {
            b.trip(xv, &[hm(24, 30), hm(24, 49)]);
        }
        b.trip(ox, &[hm(0, 10), hm(0, 20)]);
        let (t, c) = (b.trip(xv, &[hm(0, 35), hm(0, 50)]), b.trip(vd, &[hm(0, 50), hm(1, 10)]));
        b.cont(t, c, NONE);
        let (w, vs, eve) = (World::new(b), [v], std::sync::atomic::AtomicBool::new(false));
        let via = [stop_via(&vs, 0)];
        let q = Query { window: 3600, transfer_margin: 120, eve: Some(&eve), ..w.q(hm(0, 5), o, d).via(&via).1 };
        assert_eq!((w.rt.plan(&q)[0].arr, eve.load(Ordering::Relaxed)), (hm(1, 10), late_bus));
    }
}

#[test]
fn lower_bounds_edge_cases() {
    let empty = |rt: &Router| footpaths(rt.timetable().stops.len(), &[]);
    let (rt, _, o, d) = two_ways(hm(7, 58), |b, w, d| {
        let ([y, z], rail) = (b.stops(["Y", "Z"]), b.line("rail", Mode::Rail));
        let (a, c) =
            (b.trip_at(rail, &[w, y], &[hm(7, 45), hm(7, 50)]), b.trip_at(rail, &[z, d], &[hm(7, 50), hm(7, 55)]));
        b.cont(a, c, NONE);
        vec![a, c]
    });
    check_two_ways(&rt, o, d, &empty(&rt), 120, None, hm(7, 55));

    let (rt, _, o, d) = two_ways(hm(8, 1), |b, w, d| {
        let (p, rail) = (b.stop("P"), b.line("rail", Mode::Rail));
        let pa = b.pattern(rail, &[p, w, d]);
        vec![b.trip_on(pa, 0, &[(hm(7, 30), hm(7, 30)), (hm(7, 40), hm(7, 50)), (hm(8, 0), hm(8, 0))])]
    });
    check_two_ways(&rt, o, d, &empty(&rt), 120, None, hm(8, 0));

    let (rt, trips, o, d) = two_ways(hm(7, 56), |b, w, d| {
        let l = b.line("rail", Mode::Rail);
        vec![b.trip_at(l, &[w, d], &[hm(7, 40), hm(8, 0)])]
    });
    let live = TestLive::one(QD, trips[0], TripLive::from_delays(&[0, -300], &[300, -300]));
    check_two_ways(&rt, o, d, &empty(&rt), 120, Some(&live), hm(7, 55));
    check_two_ways(&rt, o, d, &empty(&rt), 120, Some(&GlobalOnly(&live)), hm(7, 55));

    for at_m in [0, 900] {
        let (rt, trips, o, d) = two_ways(hm(7, 51), |b, w, d| {
            let (m, l) = (b.stop("M"), b.line("rail", Mode::Rail));
            vec![b.trip_at(l, &[w, m, d], &[hm(7, 28), hm(7, 38), hm(7, 48)])]
        });
        let live = TestLive::one(
            QD,
            trips[0],
            TripLive::from_delays(&[900, at_m, 120], &[900, at_m, 120]).with_skipped(&[false, true, false]),
        );
        check_two_ways(&rt, o, d, &empty(&rt), 120, Some(&live), hm(7, 50));
    }

    let (rt, _, o, d) = two_ways(hm(8, 0), |b, w, d| {
        let l = b.line("rail", Mode::Rail);
        vec![b.trip_at(l, &[w, d], &[hm(7, 45), hm(7, 50)])]
    });
    let (fp, far) = (empty(&rt), Secs::MAX - 100);
    let (acc, egr) = ([(o, 0)], [(d, far)]);
    let mut q = Query::new(D0 + 4, hm(7, 25) - DAY, &acc, &egr, &fp);
    (q.window, q.max_arr) = (1800, Some(hm(7, 50) - DAY + far));
    check_bounds_same(&rt, &q, "saturated");
    assert_eq!(
        rt.plan(&q).iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(),
        vec![(hm(7, 30) - DAY, hm(7, 50) - DAY + far)]
    );

    let mut b = Builder::new();
    let ([o, w, d, y, y2, z, z2], bus) = (b.stops(["O", "W", "D", "Y", "Y2", "Z", "Z2"]), b.line("bus", Mode::Bus));
    for (stops, times) in [
        ([o, w], [hm(7, 30), hm(7, 40)]),
        ([o, d], [hm(7, 45), hm(7, 58)]),
        ([w, y2], [hm(7, 45), hm(7, 50)]),
        ([z2, d], [hm(7, 52), hm(7, 56)]),
    ] {
        b.trip_at(bus, &stops, &times);
    }
    let mut tt = b.build().tt;
    (tt.stops[y2 as usize].station, tt.stops[z2 as usize].station) = (y, z);
    let rt = Router::new(Arc::new(tt));
    check_two_ways(&rt, o, d, &footpaths(7, &[(y, z, 0, 600), (y2, z2, 0, 60)]), 0, None, hm(7, 56));

    let (rt, _, o, d) = two_ways(hm(7, 52), |b, w, d| {
        let ((y, z), rail) = ((b.stop("Y"), b.stop_at("Z", 50_000.0, 0.0)), b.line("rail", Mode::Rail));
        vec![b.trip_at(rail, &[w, y], &[hm(7, 40), hm(7, 45)]), b.trip_at(rail, &[z, d], &[hm(7, 47), hm(7, 51)])]
    });
    check_two_ways(&rt, o, d, &footpaths(5, &[(3, 4, 0, 120)]), 0, None, hm(7, 51));
}

// --- via routing & brute-force tests ---

fn stop_via<'a>(stops: &'a [StopIdx], stay: Secs) -> Via<'a> {
    Via { stops, stay, ..Default::default() }
}

#[test]
fn via_station_stays_seated_and_order() {
    // 1. Force route through V; no-transfer fails; empty via fails.
    let w = net(
        3,
        &[
            (Mode::Rail, &[0, 2], &[hm(8, 0), hm(8, 30)]),
            (Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 20)]),
            (Mode::Rail, &[1, 2], &[hm(8, 30), hm(9, 0)]),
        ],
    );
    assert_eq!(rides0(&w.go(hm(7, 50), 0, 2)), vec![(w.t(0), 0, 1)]);
    let v1 = [stop_via(&[1], 0)];
    let js = w.q(hm(7, 50), 0, 2).via(&v1).run();
    assert_eq!(
        (js.len(), rides(&js[0]), js[0].dep, js[0].arr, js[0].transfers),
        (1, vec![(w.t(1), 0, 1), (w.t(2), 0, 1)], hm(8, 0), hm(9, 0), 1)
    );
    assert_eq!(
        js[0].legs[2],
        Leg::Transfer { from: 1, to: 1, dep: hm(8, 20), arr: hm(8, 20), var_m: 0, fix_s: 0, stay: 0 }
    );
    assert!(w.q(hm(7, 50), 0, 2).via(&v1).max_tr(0).run().is_empty());
    assert!(w.q(hm(7, 50), 0, 2).via(&[Via::default()]).run().is_empty());

    // 2. Stay duration (short vs 15m) + walk after stay.
    let mut b = Builder::new();
    let ([a, v, v2, z], l) = (b.stops(["A", "V", "V2", "Z"]), b.line("1", Mode::Rail));
    let (to_v, from_v, from_v2) = (b.pattern(l, &[a, v]), b.pattern(l, &[v, z]), b.pattern(l, &[v2, z]));
    let (t1, at_v) = (b.trip(to_v, &[hm(8, 0), hm(8, 20)]), b.every(from_v, hm(8, 21), 600, 5, &[0, 1800]));
    let at_v2 = [b.trip(from_v2, &[hm(8, 27), hm(8, 57)]), b.trip(from_v2, &[hm(8, 47), hm(9, 17)])];
    let w = World::new(b);
    let fp = footpaths(4, &[(v, v2, 300, 0), (v2, v, 300, 0)]);
    let js = w.q(hm(7, 50), a, z).fp(&fp).via(&[stop_via(&[v], 60)]).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(at_v2[0]), 0, 1)], hm(8, 57)));
    assert_eq!(
        js[0].legs[2],
        Leg::Transfer { from: v, to: v2, dep: hm(8, 21), arr: hm(8, 21) + 231, var_m: 300, fix_s: 0, stay: 60 }
    );
    let js = w.q(hm(7, 50), a, z).fp(&fp).via(&[stop_via(&[v], 900)]).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(at_v[2]), 0, 1)], hm(9, 11)));
    assert_eq!(
        js[0].legs[2],
        Leg::Transfer { from: v, to: v, dep: hm(8, 35), arr: hm(8, 35), var_m: 0, fix_s: 0, stay: 900 }
    );

    // 3. Seated through via (direct, continuation at X and Y, stay at X, onboard).
    let mut b = Builder::new();
    let ([a, v, x, y, z], l) = (b.stops(["A", "V", "X", "Y", "Z"]), b.line("1", Mode::Rail));
    let t = b.trip_at(l, &[a, v, z], &[hm(8, 0), hm(8, 10), hm(8, 30)]);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, y, z]));
    let (t1, t2, later) = (
        b.trip(p1, &[hm(9, 0), hm(9, 30)]),
        b.trip(p2, &[hm(9, 31), hm(9, 45), hm(10, 0)]),
        b.trip(p2, &[hm(10, 31), hm(10, 45), hm(11, 0)]),
    );
    b.cont(t1, t2, NONE);
    let w = World::new(b);
    let js = w.q(hm(7, 50), a, z).via(&[stop_via(&[v], 0)]).run();
    assert_eq!((js.len(), rides(&js[0]), js[0].transfers, js[0].arr), (1, vec![(w.t(t), 0, 2)], 0, hm(8, 30)));
    for max_tr in [5, 0] {
        let js = w.q(hm(8, 50), a, z).via(&[stop_via(&[x], 0)]).max_tr(max_tr).run();
        assert_eq!((js.len(), js[0].transfers), (1, 0));
        assert_eq!(
            js[0].legs[1..3],
            [
                Leg::Ride {
                    trip: w.t(t1),
                    date: QD,
                    from_pos: 0,
                    to_pos: 1,
                    dep: hm(9, 0),
                    arr: hm(9, 30),
                    stay_seated: false,
                    onboard: false
                },
                Leg::Ride {
                    trip: w.t(t2),
                    date: QD,
                    from_pos: 0,
                    to_pos: 2,
                    dep: hm(9, 31),
                    arr: hm(10, 0),
                    stay_seated: true,
                    onboard: false
                },
            ]
        );
    }
    let js = w.q(hm(8, 50), a, z).via(&[stop_via(&[y], 0)]).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 2)], hm(10, 0)));
    let js = w.q(hm(8, 50), a, z).via(&[stop_via(&[x], 60)]).run();
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)], 1));
    let ob = Some(Onboard { trip: w.t(t), date: QD, next_pos: 1 });
    let js = w.pq(hm(8, 5), &[], &[(z, 0)]).ob(ob).via(&[stop_via(&[v], 0)]).run();
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t), 1, 2)], 0, hm(8, 30)));

    // 4. Via without stay still obeys transfer margin when changing.
    let w = net(
        4,
        &[
            (Mode::Rail, &[0, 1, 2], &[hm(8, 0), hm(8, 20), hm(8, 40)]),
            (Mode::Rail, &[1, 3], &[hm(8, 21), hm(8, 50)]),
            (Mode::Rail, &[1, 3], &[hm(8, 23), hm(8, 55)]),
        ],
    );
    let js = w.q(hm(7, 50), 0, 3).via(&[stop_via(&[1], 0)]).run();
    assert_eq!(
        (js.len(), rides0(&js), js[0].transfers, js[0].arr),
        (1, vec![(w.t(0), 0, 1), (w.t(2), 0, 1)], 1, hm(8, 55))
    );

    // 5. Range + arrive-by.
    let mut b = Builder::new();
    let ([a, v, z], l) = (b.stops(["A", "V", "Z"]), b.line("1", Mode::Rail));
    let (direct, to_v, from_v) = (b.pattern(l, &[a, z]), b.pattern(l, &[a, v]), b.pattern(l, &[v, z]));
    b.every(direct, hm(8, 0), 600, 12, &[0, 900]);
    b.every(to_v, hm(8, 0), 1800, 4, &[0, 1200]);
    b.every(from_v, hm(8, 25), 1800, 4, &[0, 1800]);
    let (vs, w) = ([v], World::new(b));
    let via = [stop_via(&vs, 0)];
    let js = w.q(hm(7, 50), a, z).win(hm(2, 0)).via(&via).run();
    assert_eq!(
        js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(),
        [(hm(8, 0), hm(8, 55)), (hm(8, 30), hm(9, 25)), (hm(9, 0), hm(9, 55)), (hm(9, 30), hm(10, 25))]
    );
    assert_eq!(
        arrs(&w.q(hm(7, 50), a, z).win(hm(2, 0)).max_arr(Some(hm(9, 30))).via(&via).run()),
        [hm(8, 55), hm(9, 25)]
    );

    // 6. Two vias in order, reversed order, and 4th via ignored (MAX_VIA).
    let w = net(
        4,
        &[
            (Mode::Rail, &[0, 1, 2, 3], &[hm(8, 0), hm(8, 10), hm(8, 20), hm(8, 30)]),
            (Mode::Rail, &[2, 1], &[hm(8, 40), hm(8, 50)]),
            (Mode::Rail, &[1, 3], &[hm(9, 0), hm(9, 10)]),
        ],
    );
    let js = w.q(hm(7, 50), 0, 3).via(&[stop_via(&[1], 0), stop_via(&[2], 0)]).run();
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(0), 0, 3)], 0));
    let js = w.q(hm(7, 50), 0, 3).via(&[stop_via(&[2], 0), stop_via(&[1], 300)]).run();
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(0), 0, 2), (w.t(1), 0, 1), (w.t(2), 0, 1)], 2));
    let js = w.q(hm(7, 50), 0, 3).via(&[stop_via(&[1], 0), stop_via(&[2], 0), stop_via(&[1], 0), Via::default()]).run();
    assert_eq!(rides0(&js), vec![(w.t(0), 0, 2), (w.t(1), 0, 1), (w.t(2), 0, 1)]);
}

#[test]
fn via_edge_cases_walks_and_live() {
    // 7. Overtaken train still wins seated through via.
    let w = net(
        3,
        &[
            (Mode::Rail, &[0, 1, 2], &[hm(7, 58), hm(8, 29), hm(9, 0)]),
            (Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 28)]),
            (Mode::Rail, &[1, 2], &[hm(9, 29), hm(10, 0)]),
        ],
    );
    let via = [stop_via(&[1], 0)];
    let js = w.q(hm(7, 50), 0, 2).via(&via).run();
    assert_eq!((rides0(&js), js[0].arr, js[0].transfers), (vec![(w.t(0), 0, 2)], hm(9, 0), 0));
    assert!(w.q(hm(7, 50), 0, 2).win(hm(1, 0)).via(&via).run().iter().any(|j| rides(j) == [(w.t(0), 0, 2)]));
    assert_eq!(rides0(&w.q(hm(7, 50), 0, 2).max_tr(0).via(&via).run()), vec![(w.t(0), 0, 2)]);
    assert_eq!(w.q(hm(7, 50), 0, 2).max_arr(Some(hm(9, 0))).via(&via).run().len(), 1);
    assert!(w.q(hm(7, 50), 0, 2).max_arr(Some(hm(8, 59))).via(&via).run().is_empty());

    // 8 & 9. Via walked to from start & destination a walk from via.
    let mut b = Builder::new();
    let ([a, v, z], l) = (b.stops(["A", "V", "Z"]), b.line("1", Mode::Rail));
    b.trip_at(l, &[a, z], &[hm(8, 0), hm(8, 20)]);
    let vz = b.pattern(l, &[v, z]);
    let from_v = b.every(vz, hm(8, 0), 600, 4, &[0, 900]);
    let w = World::new(b);
    let js = w.pq(hm(8, 0), &[(a, 0), (v, 120)], &[(z, 0)]).via(&[stop_via(&[v], 900)]).run();
    assert_eq!(
        (rides0(&js), js[0].transfers, js[0].arr, js[0].legs[0]),
        (vec![(w.t(from_v[2]), 0, 1)], 0, hm(8, 35), Leg::Access { to: v, dep: hm(8, 3), arr: hm(8, 5) })
    );
    assert_eq!(
        rides0(&w.pq(hm(8, 0), &[(a, 0), (v, 120)], &[(z, 0)]).via(&[stop_via(&[v], 0)]).run()),
        vec![(w.t(from_v[1]), 0, 1)]
    );

    let w = net(3, &[(Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 20)]), (Mode::Rail, &[1, 2], &[hm(8, 45), hm(8, 50)])]);
    let js = w.pq(hm(7, 50), &[(0, 0)], &[(2, 0), (1, 180)]).via(&[stop_via(&[1], 600)]).run();
    assert_eq!(
        (rides0(&js), js[0].arr, js[0].legs[2]),
        (vec![(w.t(0), 0, 1)], hm(8, 33), Leg::Egress { from: 1, dep: hm(8, 30), arr: hm(8, 33) })
    );

    // 10. Stay shorter than change still comes before walk + margin.
    let w = net(
        4,
        &[
            (Mode::Rail, &[0, 1], &[hm(8, 0), hm(8, 20)]),
            (Mode::Rail, &[2, 3], &[hm(8, 26), hm(8, 40)]),
            (Mode::Rail, &[2, 3], &[hm(8, 28), hm(8, 42)]),
        ],
    );
    let fp = footpaths(4, &[(1, 2, 300, 0), (2, 1, 300, 0)]);
    assert_eq!(rides0(&w.q(hm(7, 50), 0, 3).fp(&fp).run())[1].0, w.t(1));
    let js = w.q(hm(7, 50), 0, 3).fp(&fp).via(&[stop_via(&[1], 60)]).run();
    assert_eq!((rides0(&js)[1].0, js[0].arr), (w.t(2), hm(8, 42)));
    assert_eq!(
        js[0].legs[2],
        Leg::Transfer { from: 1, to: 2, dep: hm(8, 21), arr: hm(8, 21) + 231, var_m: 300, fix_s: 0, stay: 60 }
    );

    // 11. Second via passed seated after staying at first.
    let w = net(
        4,
        &[
            (Mode::Rail, &[0, 1, 2, 3], &[hm(8, 0), hm(8, 10), hm(8, 20), hm(8, 30)]),
            (Mode::Rail, &[1, 2, 3], &[hm(8, 25), hm(8, 35), hm(8, 45)]),
        ],
    );
    let via = [stop_via(&[1], 300), stop_via(&[2], 0)];
    let js = w.q(hm(7, 50), 0, 3).via(&via).run();
    assert_eq!(
        (js.len(), rides0(&js), js[0].transfers, js[0].arr),
        (1, vec![(w.t(0), 0, 1), (w.t(1), 0, 2)], 1, hm(8, 45))
    );
    assert!(w.q(hm(7, 50), 0, 3).max_tr(0).via(&via).run().is_empty());

    // 17. Tie-break gets off at via instead of riding past and back.
    let w = net(
        4,
        &[
            (Mode::Bus, &[0, 1, 2], &[hm(8, 0), hm(8, 10), hm(8, 20)]),
            (Mode::Bus, &[2, 1, 3], &[hm(8, 30), hm(8, 40), hm(9, 0)]),
        ],
    );
    let mut live = TestLive::delayed(QD, w.t(1), 3, 2, 0);
    live.index(w.tt());
    let via = [stop_via(&[1], 0)];
    let mut skipped = TestLive::skipped(QD, w.t(1), 3, 1);
    skipped.index(w.tt());
    for win in [0, hm(1, 0)] {
        let query = || w.q(hm(7, 50), 0, 3).win(win).via(&via);
        for js in [query().run(), query().live(&live).run()] {
            assert_eq!((js.len(), rides0(&js), js[0].arr), (1, vec![(w.t(0), 0, 1), (w.t(1), 1, 2)], hm(9, 0)));
        }
        // If the second bus skips the via, changing at stop 2 is necessary.
        assert_eq!(rides0(&query().live(&skipped).run()), [(w.t(0), 0, 2), (w.t(1), 0, 2)]);
    }

    // 18. Passed seated by vehicle that serves the stop (stale skipped delay ignored).
    let w = net(
        6,
        &[
            (Mode::Rail, &[0, 1], &[hm(7, 30), hm(7, 50)]),
            (Mode::Rail, &[0, 3], &[hm(7, 30), hm(7, 55)]),
            (Mode::Rail, &[1, 2, 3, 4, 5], &[hm(7, 40), hm(7, 45), hm(8, 0), hm(8, 10), hm(8, 30)]),
            (Mode::Rail, &[1, 2, 3, 4, 5], &[hm(7, 55), hm(8, 0), hm(8, 20), hm(8, 25), hm(8, 45)]),
        ],
    );
    let mut live = TestLive::default();
    live.skip(QD, w.t(2), 5, 1).delay(QD, w.t(3), 5, 5, 0).skip(QD, w.t(3), 5, 3);
    let l = live.map.get_mut(&(QD, w.t(3))).unwrap();
    l.set_arr_delay(3, -1200);
    l.set_dep_delay(3, -1200);
    let js = w.q(hm(7, 20), 0, 5).live(&live).via(&[stop_via(&[2, 4], 0)]).run();
    assert_eq!((rides0(&js)[1], js[0].arr), ((w.t(2), 2, 4), hm(8, 30)));

    // 19. Via walked to between two rides.
    let mut b = Builder::new();
    let ([a, x, v, z], l) = (b.stops(["A", "X", "V", "Z"]), b.line("1", Mode::Rail));
    let (t, vz) = (b.trip_at(l, &[a, x], &[hm(8, 0), hm(8, 20)]), b.pattern(l, &[v, z]));
    let from_v = b.every(vz, hm(8, 25), 600, 6, &[0, 900]);
    let w = World::new(b);
    let fp = footpaths(4, &[(x, v, 100, 0), (v, x, 100, 0)]);
    let js = w.q(hm(7, 50), a, z).fp(&fp).via(&[stop_via(&[v], 0)]).run();
    let xfer = |stay| Leg::Transfer { from: x, to: v, dep: hm(8, 20), arr: hm(8, 20) + 77, var_m: 100, fix_s: 0, stay };
    assert_eq!(
        (rides0(&js), js[0].arr, js[0].legs[2]),
        (vec![(w.t(t), 0, 1), (w.t(from_v[0]), 0, 1)], hm(8, 40), xfer(0))
    );
    let js = w.q(hm(7, 50), a, z).fp(&fp).via(&[stop_via(&[v], 300)]).run();
    assert_eq!((rides0(&js)[1].0, js[0].legs[2]), (w.t(from_v[1]), xfer(300)));
    let js = w.q(hm(7, 50), a, z).fp(&fp).win(hm(1, 0)).via(&[stop_via(&[v], 300)]).run();
    assert_eq!(js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), [(hm(8, 0), hm(8, 50))]);

    // 20 & 21. Via at first stop of continuation & vehicle left for earlier one that continues.
    let mut b = Builder::new();
    let ([a, y, z, d], l) = (b.stops(["A", "Y", "Z", "D"]), b.line("1", Mode::Rail));
    let (t1, t2) = (b.trip_at(l, &[a, y], &[hm(8, 0), hm(8, 20)]), b.trip_at(l, &[z, d], &[hm(8, 25), hm(8, 40)]));
    b.cont(t1, t2, NONE);
    let w = World::new(b);
    for max_tr in [5, 0] {
        let js = w.q(hm(7, 50), a, d).max_tr(max_tr).via(&[stop_via(&[z], 0)]).run();
        assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 1)], 0, hm(8, 40)));
    }

    let mut b = Builder::new();
    let ([o, a, x, v, y, d], l) = (b.stops(["O", "A", "X", "V", "Y", "D"]), b.line("1", Mode::Rail));
    let f1 = b.trip_at(l, &[o, a], &[hm(7, 50), hm(8, 0)]);
    b.trip_at(l, &[o, x], &[hm(7, 50), hm(8, 0)]);
    let p = b.pattern(l, &[a, x, v, y]);
    b.trip(p, &[hm(7, 50), hm(8, 5), hm(8, 10), hm(8, 15)]);
    let (t1, t2) =
        (b.trip(p, &[hm(8, 5), hm(8, 20), hm(8, 25), hm(8, 30)]), b.trip_at(l, &[y, d], &[hm(8, 35), hm(8, 45)]));
    b.cont(t1, t2, NONE);
    let w = World::new(b);
    let js = w.q(hm(7, 40), o, d).via(&[stop_via(&[v], 0)]).run();
    assert_eq!(
        (rides0(&js), js[0].transfers, js[0].arr),
        (vec![(w.t(f1), 0, 1), (w.t(t1), 0, 3), (w.t(t2), 0, 1)], 1, hm(8, 45))
    );

    // 22. Skipped stop does not count as passed via (plain & onboard).
    let w = net(
        3,
        &[
            (Mode::Rail, &[0, 1, 2], &[hm(8, 0), hm(8, 10), hm(8, 20)]),
            (Mode::Rail, &[0, 1, 2], &[hm(9, 0), hm(9, 10), hm(9, 20)]),
        ],
    );
    let mut live = TestLive::skipped(QD, w.t(0), 3, 1);
    live.index(w.tt());
    let via = [stop_via(&[1], 0)];
    assert_eq!(rides0(&w.q(hm(7, 50), 0, 2).live(&live).via(&via).run()), vec![(w.t(1), 0, 2)]);
    assert_eq!(rides0(&w.q(hm(7, 50), 0, 2).live(&live).run()), vec![(w.t(0), 0, 2)]);
    let ob = Some(Onboard { trip: w.t(0), date: QD, next_pos: 1 });
    assert!(w.pq(hm(8, 5), &[(0, 0)], &[(2, 0)]).ob(ob).live(&live).via(&via).run().is_empty());
    assert_eq!(w.pq(hm(8, 5), &[(0, 0)], &[(2, 0)]).ob(ob).live(&live).run().len(), 1);
}

#[test]
fn via_place_walks_and_ends() {
    // 12. Place via walked to/from, from_origin, to_dest, window, onboard.
    let w = net(
        6,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[2, 3], &[hm(8, 50), hm(9, 0)]),
            (Mode::Bus, &[2, 3], &[hm(9, 20), hm(9, 30)]),
            (Mode::Bus, &[0, 3], &[hm(8, 0), hm(8, 20)]),
        ],
    );
    let (arrive, leave) = ([(1, 1200), (4, 600)], [(2, 1000), (5, 240)]);
    let place = |stay| Via { stops: &[], stay, arrive: &arrive, leave: &leave, ..Default::default() };
    let js = w.q(hm(7, 50), 0, 3).via(&[place(0)]).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(0), 0, 1), (w.t(1), 0, 1)], hm(9, 0)));
    assert_eq!(
        js[0].legs[2..4],
        [
            Leg::ToVia { via: 0, from: 1, dep: hm(8, 10), arr: hm(8, 30) },
            Leg::FromVia { via: 0, to: 2, dep: hm(8, 48) - 1000, arr: hm(8, 48) }
        ]
    );
    let js = w.q(hm(7, 50), 0, 3).via(&[Via { from_origin: Some(900), ..place(0) }]).run();
    assert_eq!((js.len(), rides0(&js), js[0].dep), (1, vec![(w.t(1), 0, 1)], hm(8, 50) - 1900));
    assert_eq!(
        js[0].legs[..2],
        [
            Leg::ToVia { via: 0, from: NONE, dep: hm(8, 50) - 1900, arr: hm(8, 50) - 1000 },
            Leg::FromVia { via: 0, to: 2, dep: hm(8, 50) - 1000, arr: hm(8, 50) },
        ]
    );
    let (egr_t, via_end) = ([(3, 0), (5, 120)], [Via { to_dest: Some(360), ..place(600) }]);
    let js = w.pq(hm(7, 50), &[(0, 0)], &egr_t).via(&via_end).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(0), 0, 1)], hm(8, 46)));
    assert_eq!(
        js[0].legs[2..],
        [
            Leg::ToVia { via: 0, from: 1, dep: hm(8, 10), arr: hm(8, 30) },
            Leg::FromVia { via: 0, to: NONE, dep: hm(8, 40), arr: hm(8, 46) }
        ]
    );
    assert!(w.pq(hm(7, 30), &[(0, 0)], &egr_t).win(hm(1, 0)).via(&via_end).run().iter().any(|j| j.arr == hm(8, 46)));
    let ob = Some(Onboard { trip: w.t(0), date: QD, next_pos: 1 });
    assert_eq!(w.pq(hm(8, 5), &[], &egr_t).ob(ob).via(&via_end).run()[0].arr, hm(8, 46));

    // 13. Station via walked on from, but not between its own stops.
    let w = net(
        5,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[2, 4], &[hm(8, 20), hm(8, 40)]),
            (Mode::Bus, &[3, 4], &[hm(8, 30), hm(8, 50)]),
        ],
    );
    let via = [Via {
        stops: &[1, 2],
        stay: 0,
        arrive: &[(1, 0), (2, 0)],
        leave: &[(1, 0), (2, 0), (3, 600)],
        ..Default::default()
    }];
    let js = w.q(hm(7, 50), 0, 4).via(&via).run();
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(0), 0, 1), (w.t(2), 0, 1)], hm(8, 50)));
    assert_eq!(
        js[0].legs[2..4],
        [
            Leg::ToVia { via: 0, from: 1, dep: hm(8, 10), arr: hm(8, 10) },
            Leg::FromVia { via: 0, to: 3, dep: hm(8, 18), arr: hm(8, 28) }
        ]
    );

    // 14. Place reached before midnight with no walk to destination yields empty.
    let w = net(4, &[(Mode::Bus, &[0, 1], &[hm(23, 10), hm(23, 20)])]);
    let via = [Via { stops: &[], stay: 0, arrive: &[(1, 600)], leave: &[(2, 60)], ..Default::default() }];
    for win in [0, hm(2, 0)] {
        assert!(w.q(hm(23, 0) - DAY, 0, 3).win(win).via(&via).run().is_empty());
    }

    // 15. Place via followed by station via at the stop walked to.
    let w = net(
        4,
        &[
            (Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 10)]),
            (Mode::Bus, &[2, 3], &[hm(8, 30), hm(8, 50)]),
            (Mode::Bus, &[2, 3], &[hm(8, 40), hm(9, 0)]),
        ],
    );
    let (arrive, leave, ys) = ([(1, 300)], [(2, 300)], [2]);
    let via = [Via { stops: &[], stay: 300, arrive: &arrive, leave: &leave, ..Default::default() }, stop_via(&ys, 300)];
    let js = w.q(hm(7, 50), 0, 3).via(&via).run();
    assert_eq!(
        (rides0(&js), js[0].arr, js[0].legs[3]),
        (
            vec![(w.t(0), 0, 1), (w.t(2), 0, 1)],
            hm(9, 0),
            Leg::FromVia { via: 0, to: 2, dep: hm(8, 28), arr: hm(8, 33) }
        )
    );
    assert!(w.q(hm(7, 50), 0, 3).win(hm(1, 0)).via(&via).run().iter().any(|j| j.arr == hm(9, 0)));
    assert_eq!(
        w.pq(hm(8, 5), &[], &[(3, 0)]).ob(Some(Onboard { trip: w.t(0), date: QD, next_pos: 1 })).via(&via).run()[0].arr,
        hm(9, 0)
    );
    let via_o = [Via { from_origin: Some(600), ..via[0] }, via[1]];
    let js = w.q(hm(7, 50), 0, 3).via(&via_o).run();
    assert_eq!((rides0(&js), js[0].dep, js[0].arr), (vec![(w.t(1), 0, 1)], hm(8, 5), hm(8, 50)));
    assert_eq!(
        js[0].legs[..2],
        [
            Leg::ToVia { via: 0, from: NONE, dep: hm(8, 5), arr: hm(8, 15) },
            Leg::FromVia { via: 0, to: 2, dep: hm(8, 20), arr: hm(8, 25) }
        ]
    );
    assert!(w
        .q(hm(7, 50), 0, 3)
        .win(hm(1, 0))
        .via(&via_o)
        .run()
        .iter()
        .any(|j| (j.dep, j.arr) == (hm(8, 5), hm(8, 50))));

    // 16. Straight walks from origin and to destination beat detours via S.
    let w = net(5, &[(Mode::Bus, &[0, 2], &[hm(8, 0), hm(8, 10)]), (Mode::Bus, &[3, 4], &[hm(8, 12), hm(8, 30)])]);
    let place =
        Via { stops: &[], stay: 0, arrive: &[(1, 900), (2, 300)], leave: &[(1, 900), (3, 300)], ..Default::default() };
    let via_s = [Via { from_origin: Some(300), ..place }];
    for (win, max_arr) in [(0, None), (hm(1, 0), None), (hm(1, 0), Some(hm(8, 30)))] {
        let js = w.pq(hm(8, 0), &[(1, 900)], &[(4, 0)]).win(win).max_arr(max_arr).via(&via_s).run();
        let want = (
            vec![(w.t(1), 0, 1)],
            hm(8, 2),
            hm(8, 30),
            Leg::ToVia { via: 0, from: NONE, dep: hm(8, 2), arr: hm(8, 7) },
        );
        assert_eq!((rides0(&js), js[0].dep, js[0].arr, js[0].legs[0]), want);
    }
    let via_e = [Via { to_dest: Some(300), ..place }];
    for (win, max_arr) in [(0, None), (hm(1, 0), Some(hm(8, 20)))] {
        let js = w.pq(hm(7, 50), &[(0, 0)], &[(1, 900)]).win(win).max_arr(max_arr).via(&via_e).run();
        assert_eq!(
            (rides0(&js), js[0].arr, js[0].legs[3]),
            (vec![(w.t(0), 0, 1)], hm(8, 20), Leg::FromVia { via: 0, to: NONE, dep: hm(8, 15), arr: hm(8, 20) })
        );
    }
}

#[test]
fn random_via_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=30 {
        let (w, fps) = gen_world(seed + 300, false, false);
        let (n, mut rng) = (w.tt().stops.len() as u64, Rng(seed * 61 + 7));
        for _ in 0..20 {
            let mut case = random_case(&mut rng, n as usize);
            if rng.below(2) == 0 {
                case.window = rng.range(1, 16) * 900;
            }
            let nv = rng.range(1, 3) as usize;
            let stops: Vec<Vec<StopIdx>> =
                (0..nv).map(|_| (0..rng.range(0, 2)).map(|_| rng.below(n) as StopIdx).collect()).collect();
            let walks = |rng: &mut Rng, own: &[StopIdx]| -> Vec<(StopIdx, Secs)> {
                let mut v: Vec<_> =
                    (0..rng.range(1, 3)).map(|_| (rng.below(n) as StopIdx, rng.range(0, 20) * 45)).collect();
                v.extend(own.iter().map(|&s| (s, 0)));
                v.sort_by_key(|&(s, w)| (s, -w));
                v.dedup_by_key(|x| x.0);
                v
            };
            let places: Vec<_> = stops
                .iter()
                .map(|s| (s.is_empty() || rng.below(2) == 0).then(|| [walks(&mut rng, s), walks(&mut rng, s)]))
                .collect();
            let (from_origin, to_dest) = (
                (rng.below(2) == 0).then(|| rng.range(0, 20) * 90),
                (rng.below(2) == 0).then(|| rng.range(0, 20) * 90),
            );
            let via: Vec<Via> = stops
                .iter()
                .zip(&places)
                .map(|(s, p)| {
                    let (arrive, leave) = p.as_ref().map_or((&[][..], &[][..]), |p| (&p[0][..], &p[1][..]));
                    Via {
                        stops: s,
                        stay: [0, 0, 60, 300, 900][rng.below(5) as usize],
                        arrive,
                        leave,
                        from_origin,
                        to_dest,
                    }
                })
                .collect();
            if from_origin.is_some() && rng.below(3) == 0 {
                case.acc.clear();
            }
            if to_dest.is_some() && rng.below(3) == 0 {
                case.egr.clear();
            }
            let q = Query { via: &via, ..case.q(&fps[0]) };
            let js = w.plan(&q);
            if q.window == 0 {
                assert_eq!(
                    sorted(js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect()),
                    oracle(w.tt(), &q, q.from, INF - 100_000),
                    "seed {seed}"
                );
            } else {
                assert_eq!(
                    sorted(js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect()),
                    oracle_range(w.tt(), &q),
                    "seed {seed}"
                );
            }
            found += js.len();
        }
    }
    assert!(found > 600, "too few journeys: {found}");
}

#[test]
#[ignore]
fn plain_hot_bench() {
    for origins in [8, 120] {
        let mut b = Builder::new();
        let ([hub, z], l) = (b.stops(["hub", "end"]), b.line("R", Mode::Bus));
        let p = b.pattern(l, &[hub, z]);
        b.every(p, hm(8, 10), 1800, 6, &[0, 900]);
        let mut access = Vec::new();
        for i in 0..origins {
            let a = b.stop(&format!("A{i}"));
            let pa = b.pattern(l, &[a, hub]);
            access.push((a, (i * 37) % 700));
            b.every(pa, hm(8, 0) + (i * 60) % 600, 600, 9, &[0, 1200 + i % 10]);
        }
        let (w, egr) = (World::new(b), [(z, 0)]);
        let q = Query { window: 3600, ..Query::new(QD, hm(8, 0), &access, &egr, &w.none) };
        assert!(!w.rt.plan(&q).is_empty());
        let (mut duration, mut total, count) = (Vec::new(), 0, if origins == 8 { 1500 } else { 100 });
        for _ in 0..9 {
            let start = std::time::Instant::now();
            for _ in 0..count {
                total += std::hint::black_box(w.rt.plan(std::hint::black_box(&q))).len();
            }
            duration.push(start.elapsed().as_nanos() / count);
        }
        duration.sort();
        println!("bench: origins={origins} n={total} median {} ns/plan series {duration:?}", duration[4]);
    }
    let (mut digest, mut total) = (0u64, 0usize);
    for seed in 1..=25 {
        let ((w, fps), mut rng) = (gen_world(seed + 120, false, false), Rng(seed * 47 + 1));
        for _ in 0..100 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            case.window = rng.range(0, 16) * 900;
            for j in w.rt.plan(&case.q(&fps[0])) {
                total += 1;
                for x in [j.dep as u64, j.arr as u64, j.transfers as u64] {
                    digest = digest.wrapping_mul(1_000_003) ^ x;
                }
                for (t, a, b) in rides(&j) {
                    digest = digest.wrapping_mul(1_000_003) ^ ((t as u64) << 32 | (a as u64) << 16 | b as u64);
                }
            }
        }
    }
    println!("plain sample {total} digest {digest}");
}
