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
fn scratch_is_clean_between_queries_and_threads() {
    let w = net(
        5,
        &[
            (Mode::Rail, &[0, 1, 2], &[hm(8, 0), hm(8, 20), hm(8, 40)]),
            (Mode::Rail, &[0, 1, 2], &[hm(9, 0), hm(9, 20), hm(9, 40)]),
            (Mode::Bus, &[1, 3, 4], &[hm(8, 25), hm(8, 40), hm(8, 55)]),
            (Mode::Bus, &[2, 4], &[hm(8, 45), hm(9, 10)]),
            (Mode::Tram, &[0, 3, 4], &[hm(8, 10), hm(8, 50), hm(9, 5)]),
        ],
    );
    let fp = crowfly_footpaths(w.tt(), 500.0, 1.3);
    let cases = [(0, 4, hm(7, 50), 0), (0, 4, hm(7, 50), 5400), (1, 4, hm(8, 0), 3600), (0, 2, hm(8, 30), 3600)];
    let run = |(a, b, from, win): (StopIdx, StopIdx, Secs, Secs)| w.q(from, a, b).win(win).fp(&fp).run();
    let reference: Vec<_> = cases.iter().map(|&c| std::thread::scope(|s| s.spawn(|| run(c)).join().unwrap())).collect();
    std::thread::scope(|s| {
        for t in 0..4 {
            let (cases, reference, run) = (&cases, &reference, &run);
            s.spawn(move || {
                for r in 0..4 {
                    for i in 0..cases.len() {
                        let k = (i + t + r) % cases.len();
                        assert_eq!(run(cases[k]), reference[k]);
                    }
                }
            });
        }
    });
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

    // 3. Seated through via (direct, continuation, stay, onboard).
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
    let js = w.q(hm(8, 50), a, z).via(&[stop_via(&[x], 0)]).max_tr(0).run();
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 2)], 0));
    let js = w.q(hm(8, 50), a, z).via(&[stop_via(&[x], 60)]).run();
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)], 1));
    let ob = Some(Onboard { trip: w.t(t), date: QD, next_pos: 1 });
    let js = w.pq(hm(8, 5), &[], &[(z, 0)]).ob(ob).via(&[stop_via(&[v], 0)]).run();
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t), 1, 2)], 0, hm(8, 30)));

    // 4. Two vias in order, reversed order, and 4th via ignored (MAX_VIA).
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
}

#[test]
fn memo_keys_do_not_collide() {
    let w = net(2, &[(Mode::Bus, &[0, 1], &[hm(8, 0), hm(8, 20)])]);
    let live_a = TestLive::delayed(QD, w.t(0), 2, 0, 120);
    let live_b = TestLive::delayed(QD, w.t(0), 2, 0, 600);
    w.rt.remember(true);
    let a = w.go_live(hm(8, 0), 0, 1, &live_a);
    let b = w.go_live(hm(8, 0), 0, 1, &live_b);
    assert_eq!((arrs(&a), arrs(&b)), (vec![hm(8, 22)], vec![hm(8, 30)]));
    let mut q_none = w.q(hm(8, 0), 0, 1).1;
    let q_neg = Query { max_arr: Some(-1), ..q_none };
    q_none.max_arr = None;
    assert!(w.rt.plan(&q_neg).is_empty() && arrs(&w.rt.plan(&q_none)) == [hm(8, 20)]);
    w.rt.remember(false);
}
